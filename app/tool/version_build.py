"""Gives a release build versioned addresses (run by firebase.json before a deploy).

    python3 tool/version_build.py [build/web]

Flutter names its files the same in every build, so without this the browser
must ask about each of them on every visit. The code and assets move under
`v/<content hash>/`, which is cached for good (firebase.json); index.html is
always asked for, and names the current version, so a deploy shows at once.
It also starts the downloads the page is certain to need while it is still
being read. Run twice, it does nothing.
"""
import hashlib
import json
import re
import shutil
import sys
from pathlib import Path

APP = Path(__file__).resolve().parents[1]
BUILD = Path(sys.argv[1] if len(sys.argv) > 1 else APP / 'build/web').resolve()
LOAD = '_flutter.loader.load();'
SDK = 'https://www.gstatic.com/firebasejs'


def firebase_version():
    """The Firebase JS SDK this build's FlutterFire loads."""
    config = APP / '.dart_tool/package_config.json'
    root = next(p['rootUri'] for p in json.loads(config.read_text())['packages'] if p['name'] == 'firebase_core_web')
    source = Path(root.removeprefix('file://')) / 'lib/src/firebase_sdk_version.dart'
    return re.search(r"supportedFirebaseJsSdkVersion = '([\d.]+)'", source.read_text())[1]


def main():
    code = BUILD / 'main.dart.js'
    if not code.exists():
        if (BUILD / 'v').is_dir():
            return print('already versioned')
        sys.exit(f'{code}: no build')
    files = [code, *sorted(p for p in (BUILD / 'assets').rglob('*') if p.is_file())]
    digest = hashlib.sha256()
    for f in files:
        digest.update(str(f.relative_to(BUILD)).encode() + b'\0' + f.read_bytes())
    base = f'v/{digest.hexdigest()[:16]}'
    shutil.rmtree(BUILD / 'v', ignore_errors=True)
    (BUILD / base).mkdir(parents=True)
    code.rename(BUILD / base / code.name)
    # A copy: tabs opened before the deploy, and the push worker, use the plain address.
    shutil.copytree(BUILD / 'assets', BUILD / base / 'assets')

    boot = (BUILD / 'flutter_bootstrap.js').read_text()
    page = (BUILD / 'index.html').read_text()
    tag = '<script src="flutter_bootstrap.js" async></script>'
    if boot.count(LOAD) != 1 or tag not in page or '</head>' not in page:
        sys.exit('flutter_bootstrap.js or index.html changed shape: update tool/version_build.py')
    boot = boot.replace(LOAD, f'_flutter.loader.load({{config: {{entrypointBaseUrl: "/{base}/", assetBase: "/{base}/"}}}});')
    boot = re.sub(r'//# sourceMappingURL=.*', '', boot).replace('</script', '<\\/script')
    sdk = f'{SDK}/{firebase_version()}'
    hints = [f'<link rel="preload" as="script" href="/{base}/main.dart.js">',
             *(f'<link rel="modulepreload" crossorigin href="{sdk}/firebase-{m}.js">' for m in ('app', 'auth', 'firestore-pipelines'))]
    page = page.replace('</head>', '  ' + '\n  '.join(hints) + '\n</head>')
    page = page.replace('src="assets/', f'src="/{base}/assets/').replace(tag, f'<script>\n{boot}\n</script>')
    (BUILD / 'index.html').write_text(page)
    # What open tabs compare themselves with (lib/ui/update_notice.dart).
    (BUILD / 'build.json').write_text(json.dumps({'build': base}))
    print(base)


main()
