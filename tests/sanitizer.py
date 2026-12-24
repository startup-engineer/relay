"""Bound test runtime on systems where sanitizer startup can hang."""
import subprocess
import sys

binary = {'thread': 'build/concurrency-tsan', 'address': 'build/midi-asan'}[sys.argv[1]]
subprocess.run([binary], check=True, timeout=20)
