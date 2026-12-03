#!/usr/bin/env python3
import pathlib
import tempfile
import unittest
from unittest.mock import patch
import verify_native_artifact as verifier


class ArtifactTest(unittest.TestCase):
    def test_architecture_mismatch_fails_before_readelf(self):
        with tempfile.TemporaryDirectory() as tmp:
            helper = pathlib.Path(tmp, 'zwrap_port')
            header = bytearray(64)
            header[:6] = b'\x7fELF\x02\x01'
            header[18:20] = (62).to_bytes(2, 'little')
            helper.write_bytes(header)
            helper.chmod(0o755)
            with patch.object(verifier.subprocess, 'check_output') as external:
                with self.assertRaisesRegex(ValueError, 'architecture'):
                    verifier.inspect(helper, 'aarch64-unknown-linux-gnu', '/lib/ld-linux-aarch64.so.1')
                external.assert_not_called()

    def test_wrong_loader_and_manifest_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            helper = pathlib.Path(tmp, 'zwrap_port')
            header = bytearray(64)
            header[:6] = b'\x7fELF\x02\x01'
            header[18:20] = (62).to_bytes(2, 'little')
            helper.write_bytes(header)
            helper.chmod(0o755)
            with patch.object(verifier.subprocess, 'check_output', side_effect=[
                    'Requesting program interpreter: /lib/actual]', '']):
                with self.assertRaisesRegex(ValueError, 'loader mismatch'):
                    verifier.inspect(helper, 'x86_64-unknown-linux-gnu', '/lib/expected')
            with patch.object(verifier.subprocess, 'check_output', side_effect=[
                    'Requesting program interpreter: /lib/actual]', '', 'wrong\n5\nwrong\n']):
                with self.assertRaisesRegex(ValueError, 'manifest'):
                    verifier.inspect(helper, 'x86_64-unknown-linux-gnu', '/lib/actual')


if __name__ == '__main__':
    unittest.main()
