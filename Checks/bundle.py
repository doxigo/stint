import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile

with tempfile.TemporaryDirectory(prefix='teamwork-bundle-checks-') as tmp:
    root = Path(tmp)
    # A fake /Applications, so no check ever touches the real install.
    script = Path('bundle.sh').read_text().replace('"/Applications/', f'"{root}/Applications/')
    assert '/Applications/' not in script.replace(f'{root}/Applications/', ''), 'every install path points at the fake'
    (root / 'bundle.sh').write_text(script)
    (root / 'Resources').mkdir()
    (root / 'Resources/AppIcon.icns').write_bytes(b'fixture')
    (root / 'Resources/AppIcon-Keito.icns').write_bytes(b'keito')
    (root / 'Info.plist').write_bytes(plistlib.dumps({'CFBundleIdentifier': 'fixture', 'CFBundleURLTypes': []}))
    bin_dir = root / 'bin'
    bin_dir.mkdir()
    stub = bin_dir / 'stub'
    stub.write_text('''#!/usr/bin/env python3
import os, pathlib, sys
name = pathlib.Path(sys.argv[0]).name
with open('calls', 'a') as out: out.write(name + ' ' + ' '.join(sys.argv[1:]) + '\\n')
if name == 'xcode-select': print('/fixture/Xcode.app/Contents/Developer')
if name == 'swift':
    if '-DKEITO' in sys.argv and os.environ.get('FAIL_KEITO'): sys.exit(1)
    products = pathlib.Path(sys.argv[sys.argv.index('--scratch-path') + 1] if '--scratch-path' in sys.argv else '.build')
    (products / 'release').mkdir(parents=True, exist_ok=True)
    (products / 'release/TeamworkTimer').write_text('keito' if '-DKEITO' in sys.argv else 'fixture')
if name == 'ditto': pathlib.Path(sys.argv[-1]).write_text('archive')
if name == 'hdiutil': pathlib.Path(sys.argv[-1]).write_text('disk image')
if name == 'xcrun' and 'notarytool' in sys.argv and os.environ.get('FAIL_NOTARY'): sys.exit(1)
''')
    stub.chmod(0o755)
    for name in ['xcode-select', 'swift', 'codesign', 'ditto', 'xcrun', 'security', 'hdiutil']:
        (bin_dir / name).symlink_to(stub)
    env = {key: value for key, value in os.environ.items()
           if key not in ['SIGNING_IDENTITY', 'NOTARY_PROFILE', 'NOTARY_KEYCHAIN', 'FAIL_NOTARY', 'FAIL_KEITO', 'TEAMWORK_CLIENT_ID', 'TEAMWORK_CLIENT_SECRET', 'TEAMWORK_REDIRECT', 'UNSIGNED_RELEASE', 'INSTALL', 'KEITO']}
    env.update(PATH=str(bin_dir) + os.pathsep + env['PATH'], CI='true')
    for identity, profile in [('', ''), ('ad-hoc', 'profile'), ('Developer ID Application: Fixture (TEST)', '')]:
        run = subprocess.run(['sh', 'bundle.sh'], cwd=root, env=dict(env, SIGNING_IDENTITY=identity, NOTARY_PROFILE=profile), capture_output=True)
        assert run.returncode != 0, 'missing/invalid signing credentials must fail'
        assert not (root / '.build').exists(), 'signing preflight must run before building'
    built = root / 'build/Stint.app/Contents/Info.plist'
    run = subprocess.run(['sh', 'bundle.sh'], cwd=root, env=dict(env, UNSIGNED_RELEASE='1', TEAMWORK_CLIENT_ID='id "x"'), capture_output=True)
    assert run.returncode == 0, run.stderr.decode()
    info = plistlib.loads(built.read_bytes())
    assert info.get('TeamworkClientID') == 'id "x"' and 'TeamworkClientSecret' not in info, 'a built-in client ID goes into the built app'
    assert info.get('TeamworkRedirect') == 'stint://oauth/callback', 'the built-in app defaults to the browser sheet'
    assert 'TeamworkClientID' not in plistlib.loads((root / 'Info.plist').read_bytes()), 'the source Info.plist is left alone'
    (root / 'calls').unlink()
    run = subprocess.run(['sh', 'bundle.sh'], cwd=root, env=dict(env, UNSIGNED_RELEASE='1', TEAMWORK_CLIENT_ID='id', TEAMWORK_CLIENT_SECRET='s'), capture_output=True)
    assert run.returncode == 0, run.stderr.decode()
    assert plistlib.loads(built.read_bytes()).get('TeamworkClientSecret') == 's', 'a built-in client secret goes in when CI has one'
    (root / 'calls').unlink()
    run = subprocess.run(['sh', 'bundle.sh'], cwd=root, env=dict(env, UNSIGNED_RELEASE='1', TEAMWORK_CLIENT_ID='id', TEAMWORK_REDIRECT='https://www.teamwork.com/callback'), capture_output=True)
    assert run.returncode == 0, run.stderr.decode()
    assert plistlib.loads(built.read_bytes()).get('TeamworkRedirect') == 'https://www.teamwork.com/callback', 'TEAMWORK_REDIRECT picks the sign-in window'
    shutil.rmtree(root / '.build')
    run = subprocess.run(['sh', 'bundle.sh'], cwd=root, env=dict(env, UNSIGNED_RELEASE='1', TEAMWORK_CLIENT_ID='id', TEAMWORK_REDIRECT='https://evil.example/callback'), capture_output=True)
    assert run.returncode != 0 and not (root / '.build').exists(), 'an unknown TEAMWORK_REDIRECT fails before building'
    (root / 'calls').unlink()
    run = subprocess.run(['sh', 'bundle.sh'], cwd=root, env=dict(env, UNSIGNED_RELEASE='1'), capture_output=True)
    assert run.returncode == 0, run.stderr.decode()
    assert 'TeamworkClientID' not in plistlib.loads(built.read_bytes()), 'no built-in client without the secret'
    calls = (root / 'calls').read_text()
    assert 'codesign --force --sign -' in calls, 'explicit unsigned release is ad-hoc signed'
    assert 'notarytool' not in calls and 'stapler' not in calls, 'unsigned release never claims notarization'
    assert (root / 'build/Stint.dmg').exists(), 'unsigned release produces the disk image'
    assert (root / 'build/Stint.zip').exists(), 'and the zip Stint updates itself from'
    assert 'KEITO' not in calls and not (root / 'build/Stint for Keito.app').exists(), 'a release is Stint alone'
    (root / 'calls').unlink()
    # A local install keeps the installed Stint's built-in client; releases and explicit env vars never take it.
    (root / '.signing').mkdir()
    (root / '.signing/dev.keychain-db').write_text('fixture')
    installed = root / 'Applications/Stint.app'
    def install_fake(bundle_id):
        if installed.is_file(): installed.unlink()  # the ditto stub installs a plain file
        (installed / 'Contents').mkdir(parents=True, exist_ok=True)
        (installed / 'Contents/Info.plist').write_bytes(plistlib.dumps(
            {'CFBundleIdentifier': bundle_id, 'TeamworkClientID': 'kept-id', 'TeamworkClientSecret': 'kept-secret'}))
    local = {key: value for key, value in env.items() if key != 'CI'}
    install_fake('com.doxigo.TeamworkTimer')
    run = subprocess.run(['sh', 'bundle.sh'], cwd=root, env=local, capture_output=True)
    assert run.returncode == 0, run.stderr.decode()
    info = plistlib.loads(built.read_bytes())
    assert (info.get('TeamworkClientID'), info.get('TeamworkClientSecret')) == ('kept-id', 'kept-secret'), 'a local install keeps the installed client'
    assert info.get('TeamworkRedirect') == 'stint://oauth/callback'
    assert b'Kept the built-in Teamwork client' in run.stdout and b'kept-' not in run.stdout + run.stderr, 'it says so, without the values'
    install_fake('com.example.Other')
    run = subprocess.run(['sh', 'bundle.sh'], cwd=root, env=local, capture_output=True)
    assert run.returncode == 0 and 'TeamworkClientID' not in plistlib.loads(built.read_bytes()), 'never from another app'
    install_fake('com.doxigo.TeamworkTimer')
    run = subprocess.run(['sh', 'bundle.sh'], cwd=root, env=dict(local, TEAMWORK_CLIENT_ID='env-id'), capture_output=True)
    assert run.returncode == 0, run.stderr.decode()
    info = plistlib.loads(built.read_bytes())
    assert info.get('TeamworkClientID') == 'env-id' and 'TeamworkClientSecret' not in info, 'explicit env vars win, with no installed secret mixed in'
    for release in [dict(env, UNSIGNED_RELEASE='1'), dict(local, UNSIGNED_RELEASE='1'), dict(local, INSTALL='0')]:
        install_fake('com.doxigo.TeamworkTimer')
        run = subprocess.run(['sh', 'bundle.sh'], cwd=root, env=release, capture_output=True)
        assert run.returncode == 0 and 'TeamworkClientID' not in plistlib.loads(built.read_bytes()), 'CI, release and INSTALL=0 builds never take it'
    # The companies' logos go into local builds only, each into its own app.
    for logo in ['teamwork', 'keito']:
        (root / '.logos' / logo).mkdir(parents=True)
        for file in ['AppIcon.icns', 'ServiceMark.svg']: (root / '.logos' / logo / file).write_text(logo + ' logo')
    def resources(name): return {path.name: path.read_bytes() for path in (root / f'build/{name}.app/Contents/Resources').iterdir()}
    for extra, name, logo in [({}, 'Stint', b'teamwork logo'), ({'KEITO': '1'}, 'Stint for Keito', b'keito logo')]:
        run = subprocess.run(['sh', 'bundle.sh'], cwd=root, env=dict(local, INSTALL='0', **extra), capture_output=True)
        assert run.returncode == 0 and resources(name) == {'AppIcon.icns': logo, 'ServiceMark.svg': logo}, 'a local build gets its own logo'
    signed_release = dict(local, SIGNING_IDENTITY='Developer ID Application: Fixture (TEST)', NOTARY_PROFILE='profile')
    for release in [dict(env, UNSIGNED_RELEASE='1'), dict(local, UNSIGNED_RELEASE='1'), signed_release]:
        run = subprocess.run(['sh', 'bundle.sh'], cwd=root, env=release, capture_output=True)
        assert run.returncode == 0 and resources('Stint') == {'AppIcon.icns': b'fixture'}, 'a release never gets a logo'
    shutil.rmtree(root / '.logos')
    # KEITO=1 builds and installs an app of its own beside Stint, and is never a release.
    install_fake('com.doxigo.TeamworkTimer')
    before = (installed / 'Contents/Info.plist').read_bytes()
    legacy = root / 'Applications/Teamwork Timer.app/Contents'
    legacy.mkdir(parents=True)
    (legacy / 'Info.plist').write_bytes(plistlib.dumps({'CFBundleIdentifier': 'com.doxigo.TeamworkTimer'}))
    run = subprocess.run(['sh', 'bundle.sh'], cwd=root, env=dict(local, KEITO='1', TEAMWORK_CLIENT_ID='id', TEAMWORK_CLIENT_SECRET='s'), capture_output=True)
    assert run.returncode == 0, run.stderr.decode()
    keito = root / 'build/Stint for Keito.app/Contents'
    info = plistlib.loads((keito / 'Info.plist').read_bytes())
    assert (info['CFBundleIdentifier'], info['CFBundleName'], info['CFBundleExecutable']) == ('com.doxigo.StintKeito', 'Stint for Keito', 'StintKeito')
    assert 'CFBundleURLTypes' not in info and not any(key.startswith('Teamwork') for key in info), "none of Stint's sign-in goes in"
    assert (keito / 'MacOS/StintKeito').read_text() == 'keito' and (keito / 'Resources/AppIcon.icns').read_bytes() == b'keito'
    assert (root / 'Applications/Stint for Keito.app').exists(), 'it installs under its own name'
    assert (installed / 'Contents/Info.plist').read_bytes() == before and legacy.exists(), 'and leaves Stint alone'
    for release in [dict(env, UNSIGNED_RELEASE='1'), dict(local, UNSIGNED_RELEASE='1'), dict(env)]:
        run = subprocess.run(['sh', 'bundle.sh'], cwd=root, env=dict(release, KEITO='1'), capture_output=True)
        assert run.returncode != 0 and b'no releases' in run.stderr, 'KEITO=1 never makes a release'
    # Without KEITO a local build makes and installs both, so a shared change reaches both; or neither, if one won't
    # compile. KEITO=0 makes Stint alone.
    second = root / 'Applications/Stint for Keito.app'
    def installs(**extra):
        """What a local build installs over the two: Stint, Stint for Keito, or both."""
        install_fake('com.doxigo.TeamworkTimer')
        second.unlink(missing_ok=True)
        run = subprocess.run(['sh', 'bundle.sh'], cwd=root, env=dict(local, **extra), capture_output=True)
        # The ditto stub leaves a plain file where it installs; until then Stint is the fake's folder.
        return run.returncode, installed.is_file(), second.exists()
    assert installs() == (0, True, True), 'a local build installs both apps'
    assert (root / 'build/Stint.app/Contents/MacOS/TeamworkTimer').read_text() == 'fixture'
    assert (keito / 'MacOS/StintKeito').read_text() == 'keito', 'each from its own compile'
    assert installs(FAIL_KEITO='1') == (1, False, False), 'neither is installed unless both compile'
    assert installs(KEITO='0') == (0, True, False), 'KEITO=0 is Stint alone'
    assert installs(KEITO='1') == (0, False, True), 'KEITO=1 is Stint for Keito alone'
    install_fake('com.doxigo.TeamworkTimer')
    (root / 'calls').unlink()
    env.update(SIGNING_IDENTITY='Developer ID Application: Fixture (TEST)', NOTARY_PROFILE='profile')
    run = subprocess.run(['sh', 'bundle.sh'], cwd=root, env=dict(env, FAIL_NOTARY='1'), capture_output=True)
    assert run.returncode != 0, 'notarization rejection must fail the build'
    calls = (root / 'calls').read_text()
    assert 'stapler staple' not in calls, 'rejected builds must not be stapled'
    (root / 'calls').unlink()
    run = subprocess.run(['sh', 'bundle.sh'], cwd=root, env=env, capture_output=True)
    assert run.returncode == 0, run.stderr.decode()
    assert 'TeamworkClientID' not in plistlib.loads(built.read_bytes()), 'signed releases never take the installed client'
    calls = (root / 'calls').read_text().splitlines()
    assert any('--options runtime --timestamp' in line for line in calls)
    assert any('codesign --verify --deep --strict' in line for line in calls)
    image = next(i for i, line in enumerate(calls) if line.startswith('hdiutil create'))
    signed = next(i for i, line in enumerate(calls) if line.startswith('codesign') and 'Stint.dmg' in line)
    submit = next(i for i, line in enumerate(calls) if 'notarytool submit build/Stint.dmg' in line)
    staple = next(i for i, line in enumerate(calls) if 'stapler staple build/Stint.dmg' in line)
    validate = next(i for i, line in enumerate(calls) if 'stapler validate build/Stint.dmg' in line)
    assert image < signed < submit < staple < validate, 'disk image is signed, then notarized, then stapled'
    assert (root / 'build/Stint.zip').exists() and any(line.startswith('ditto -c -k') for line in calls[validate:]), 'the update zip is made from the notarized app'
    assert '--options runtime' in calls[next(i for i, line in enumerate(calls) if line.startswith('codesign --force'))], 'app is signed with the hardened runtime first'
# The app takes its sign-in redirect (appRedirect in Models.swift); the repo never carries a client.
source = plistlib.loads(Path('Info.plist').read_bytes())
assert ['stint'] in [kind.get('CFBundleURLSchemes') for kind in source.get('CFBundleURLTypes', [])], 'Info.plist registers stint://'
assert not any(key.startswith('TeamworkClient') for key in source), 'Info.plist in the repo has no client ID or secret'
print('All release packaging checks passed.')
