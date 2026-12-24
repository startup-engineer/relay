import sys, tempfile, wave, subprocess
with tempfile.TemporaryDirectory() as directory:
    path = directory + '/silence.wav'
    with wave.open(path, 'wb') as file:
        file.setparams((2, 2, 48000, 0, 'NONE', ''))
        file.writeframes(bytes(128))
    subprocess.run([sys.argv[1] if len(sys.argv)>1 else 'build/engine-test', path], check=True)
