"""Measure macOS clones around an isolated Chrome launch and executor quit."""
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import tempfile
import time

spec = importlib.util.spec_from_file_location('service', Path(__file__).resolve().parents[1] / 'farm_service.py')
S = importlib.util.module_from_spec(spec)
spec.loader.exec_module(S)
temp = Path(subprocess.check_output(['getconf', 'DARWIN_USER_TEMP_DIR'], text=True).strip())
root = temp.parent / 'X'
def clones():
    return sorted(str(p) for p in root.glob('*.code_sign_clone/code_sign_clone.*'))
before = clones()
app = next(p for p in (Path('/Applications/Google Chrome.app'), Path.home() / 'Applications/Google Chrome.app') if p.exists())
with tempfile.TemporaryDirectory(prefix='clone-quit-') as profile:
    child = subprocess.Popen([str(app / 'Contents/MacOS/Google Chrome'), '--user-data-dir=' + profile,
                              '--no-first-run', '--no-default-browser-check', '--headless', 'about:blank'],
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        time.sleep(5)
        during = clones()
        S.quit_test_app(child.pid, str(app))
        child.wait(timeout=15)
        time.sleep(2)
        after = clones()
    finally:
        if child.poll() is None:
            child.kill()
            child.wait()
result = dict(before=len(before), during=len(during), after=len(after),
              created=sorted(set(during)-set(before)), remaining=sorted(set(after)-set(before)))
print(json.dumps(result, indent=2))
if result['remaining']:
    raise SystemExit('clone remains after quit')
