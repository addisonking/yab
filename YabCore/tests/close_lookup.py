"""Compile the actual YabCore Request lookup with a small tab table in a temporary directory on macOS."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class ChromiumCloseLookupTests(unittest.TestCase):
    def test_only_removed_endpoints_report_absence(self):
        source = (ROOT / 'YabCore/src/core.mm').read_text()
        start = source.index('  auto found = tabs.find(Key(S(p, @"tab")));', source.index('static void Request('))
        end = source.index('  Tab& t = found->second;', start)
        helpers = [line for line in source.splitlines()
                   if line.startswith(('static std::string Key(', 'static NSString* S('))]
        with tempfile.TemporaryDirectory(dir=os.environ.get('YAB_FARM_OUT')) as directory:
            out = Path(directory)
            (out / 'lookup_helpers.inc').write_text('\n'.join(helpers) + '\n')
            (out / 'close_lookup.inc').write_text(source[start:end])
            binary = out / 'close-lookup'
            subprocess.run(['clang++', '-std=c++20', '-fobjc-arc', '-framework', 'Foundation',
                            '-I', str(out), str(ROOT / 'YabCore/tests/close_lookup_test.mm'),
                            '-o', str(binary)], check=True)
            subprocess.run([str(binary)], check=True)


if __name__ == '__main__':
    unittest.main()
