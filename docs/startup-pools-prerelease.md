Experimental iOS arm64 MacShim for the CyPort 1.7 startup crash during 2.51 game initialization. No commercial game code, game data or installable IPA is included. The regression test and the iOS shim build run in CI; iPhone launch is not verified.

Download the two files into the same directory. For an IPA you built from your own Mac copy, containing the original CyPort 1.7 prebuilt shim:

```sh
python3 apply_startup_shim.py CyPort-original.ipa libMacShim.dylib CyPort-startup-test.ipa
```

The tool creates a separate unsigned-for-installation archive. Keep your original and sign the new IPA using your normal sideloading tool before installation. No account credentials or game data downloads are needed for this step. In LiveContainer, test only whether the import/setup screen can open first.
