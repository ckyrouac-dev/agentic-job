This contains everything I need on a fresh install of Fedora. See `setup.sh` or
`Containerfile`.

Build the Bootc base image with the optional Focusrite card number as an
environment variable:

```bash
FCP_CARD_NUMBER=1 ./build-bootc.sh base
```

Use `cat /proc/asound/cards` or `aplay -l` on the running system to find the
number. This is the ALSA card number in `/dev/snd/controlC<N>`, not the USB
device number.

The default build omits Focusrite device activation. When a card number is
provided, the image starts the matching `fcp-server` instance when its ALSA
device unit appears.

## Sessionizer sandbox

`bin/ai-sandbox.sh` can optionally expose a safe host user-session libvirt
socket to the sandbox. Sandbox creation and setup do not require libvirt; when
no safe socket is available, the launcher omits the libvirt URI and mount. See
[`sandbox/README.md`](sandbox/README.md) for the image and launcher contract.
