"""Static RGB stream owned by the menu app. EOF also stops it on app exit."""
import select
import sys
import time

import horus


def stream(hid, dev, preset, control):
    frame = horus.Lights(horus.FLAGS[preset]).frame(0)
    horus.verify_model(hid.query(dev, horus.IDENTITY))
    original = horus.config(hid.query(dev))
    packet = (horus.byte * horus.SIZE).from_buffer_copy(frame)
    horus.check(hid.open(dev, 0), "open")
    try:
        while not select.select([control], [], [], 0)[0]:
            horus.check(hid.send(dev, 2, 6, packet, horus.SIZE), "live RGB")
            if select.select([control], [], [], 0.1)[0]:
                break
    finally:
        hid.close(dev, 0)
    time.sleep(0.6)
    if horus.config(hid.query(dev)) != original:
        raise RuntimeError("Keyboard settings changed. Check the keyboard.")


if __name__ == "__main__":
    try:
        device = horus.HID()
        with device.devices() as targets:
            if len(targets) != 1:
                sys.exit("Connect one K618 PRO via USB and select a preset.")
            stream(device, targets[0], sys.argv[1], sys.stdin)
    except (RuntimeError, ValueError, OSError) as error:
        sys.exit(str(error))
