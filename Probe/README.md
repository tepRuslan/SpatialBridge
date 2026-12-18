# Spatial Bridge audio test fixture

The standalone developer check in Checks/AudioPath builds and embeds this finite
tone generator in the test bundle only. It plays 440 Hz left and 660 Hz right
at gain 0.01 for up to 12 seconds. The check captures its own fixture and
compares callback, PCM, renderer clock and clean-up results. Run the signed
test bundle in a macOS GUI session to exercise the current audio output.
