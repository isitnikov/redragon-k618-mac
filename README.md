# Horus

Horus is a macOS menu bar app for controlling RGB lighting on the Redragon K618 PRO. It streams lighting over USB while a preset is active. Choose **Default** or quit Horus to return to the keyboard’s own lighting. Saved presets stay on your Mac.

## Compatibility

| Requirement | Details |
| --- | --- |
| macOS | Sonoma 14.2 or later |
| Keyboard | One Redragon K618 PRO connected by USB cable |
| Wireless | Bluetooth and 2.4 GHz receiver connections are unsupported |

Horus checks the USB vendor and product IDs (`258a:010c`), HID report descriptor, and keyboard responses before streaming. Other K618 variants or hardware revisions may fail these checks even if they share the same USB IDs.

## Lighting controls

- **Quick switching** — Click the keyboard icon in the menu bar to choose Ukraine, USA, Texas, Equalizer, or a custom preset.
- **Custom presets** — Open **Settings… → Presets** and click **+** to copy the current colors. Paint individual keys, rows, columns, or the whole keyboard. Click **Apply** to preview on the keyboard and **Save** to keep your changes on this Mac.
- **Equalizer** — Visualize system audio on the keyboard. Choose colors for low, mid, and high frequencies, set the background color, and pick one of four animation directions.
- **Menu and startup** — Choose preset icons, control which presets appear in the menu, and optionally enable **Launch Horus at login** under **General**.

## Build and run

With the Xcode Command Line Tools installed, run these commands from the repository root.

```sh
make build
open build/Horus.app
```

The build uses Swift and Python 3 and targets the Mac’s current architecture.

If macOS blocks keyboard access, enable Horus in **System Settings → Privacy & Security → Input Monitoring**, reconnect the USB cable, and restart Horus. The Equalizer also needs **System Audio Recording** access to react to audio playing on your Mac.
