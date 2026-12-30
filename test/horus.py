#!/usr/bin/env python3
"""Redragon K618RGB-PRO • macOS / Python 3.9+, no external dependencies.
Protocol evidence: https://gitlab.com/CalcProgrammer1/OpenRGB/-/work_items/4388
"""
import argparse
import ctypes as c
import hashlib
import sys
import time
from contextlib import contextmanager

WIRED = (0x258A, 0x010C)
DONGLE = (0x3554, 0xFA09)
DESCRIPTOR = "3244325f728b9a59a78b6aa12eadd4d9069f3e15e7dd817ea2de3a10fb8c6c6f"
SIZE = 520
QUERY = bytes.fromhex("06 84 00 00 01 00 80 00").ljust(SIZE, b"\0")

def accepts(vid_pid, transport, descriptor):
    return (vid_pid == WIRED and transport == "USB"
            and hashlib.sha256(descriptor).hexdigest() == DESCRIPTOR)

def check(status, action):
    if action == "open" and (status & 0xffffffff) == 0xe00002e2:
        raise RuntimeError("IOHIDDeviceOpen: not permitted (0xe00002e2). No request sent. "
                           "Try running from Terminal; check Privacy & Security > Input Monitoring.")
    if status:
        raise RuntimeError(f"{action}: IOKit 0x{status & 0xffffffff:08x}")

ptr, idx, u32, byte = c.c_void_p, c.c_long, c.c_uint32, c.c_ubyte

class HID:
    def __init__(self):
        cf = c.CDLL('/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation')
        io = c.CDLL('/System/Library/Frameworks/IOKit.framework/IOKit')
        def api(lib, name, result, *args):
            fn = getattr(lib, name)
            fn.restype, fn.argtypes = result, args
            return fn
        self.release = api(cf,'CFRelease',None,ptr)
        self.string = api(cf,'CFStringCreateWithCString',ptr,ptr,c.c_char_p,u32)
        self.number = api(cf,'CFNumberGetValue',c.c_bool,ptr,c.c_int,ptr)
        self.stringBytes = api(cf,'CFStringGetCString',c.c_bool,ptr,ptr,idx,u32)
        self.dataLen = api(cf,'CFDataGetLength',idx,ptr)
        self.dataPtr = api(cf,'CFDataGetBytePtr',ptr,ptr)
        self.count = api(cf,'CFSetGetCount',idx,ptr)
        self.values = api(cf,'CFSetGetValues',None,ptr,ptr)
        self.create = api(io,'IOHIDManagerCreate',ptr,ptr,u32)
        self.match = api(io,'IOHIDManagerSetDeviceMatching',None,ptr,ptr)
        self.copy = api(io,'IOHIDManagerCopyDevices',ptr,ptr)
        self.prop = api(io,'IOHIDDeviceGetProperty',ptr,ptr,ptr)
        self.open = api(io,'IOHIDDeviceOpen',c.c_int,ptr,u32)
        self.close = api(io,'IOHIDDeviceClose',c.c_int,ptr,u32)
        self.send = api(io,'IOHIDDeviceSetReport',c.c_int,ptr,c.c_int,idx,ptr,idx)
        self.read = api(io,'IOHIDDeviceGetReport',c.c_int,ptr,c.c_int,idx,ptr,c.POINTER(idx))

    def get(self, dev, name):
        key = self.string(None, name.encode(), 0x08000100)
        try:
            value = self.prop(dev, key)
            if not value:
                return None
            if name == 'ReportDescriptor':
                return c.string_at(self.dataPtr(value), self.dataLen(value))
            if name in ('Product','Transport'):
                buf = c.create_string_buffer(512)
                if self.stringBytes(value,buf,len(buf),0x08000100):
                    return buf.value.decode('utf8', 'replace')
                return None
            num = c.c_int()
            if self.number(value, 3, c.byref(num)):
                return num.value
        finally:
            self.release(key)

    @contextmanager
    def devices(self, keyboard_location=None):
        manager = self.create(None, 0)
        if not manager:
            raise RuntimeError("IOHIDManagerCreate failed")
        devices = None
        try:
            self.match(manager, None)
            devices = self.copy(manager)
            if not devices:
                raise RuntimeError("No HID devices visible")
            refs = (ptr * self.count(devices))()
            self.values(devices, refs)
            found = []
            for dev in refs:
                pair = self.get(dev,'VendorID'), self.get(dev,'ProductID')
                if pair not in (WIRED, DONGLE):
                    continue
                if keyboard_location is not None:
                    if pair == WIRED and self.get(dev,'LocationID') == keyboard_location:
                        found.append(dev)
                    continue
                desc = self.get(dev, 'ReportDescriptor') or b''
                ok = (accepts(pair, self.get(dev,'Transport'), desc)
                      and self.get(dev, "MaxFeatureReportSize") == SIZE)
                label = "matched" if ok else "skipped"
                print(f"{pair[0]:04X}:{pair[1]:04X} {self.get(dev,'Product')} "
                      f"usage={self.get(dev,'PrimaryUsagePage')}:{self.get(dev,'PrimaryUsage')} "
                      f"feature={self.get(dev,'MaxFeatureReportSize')} [{label}]")
                if ok:
                    found.append(dev)
            yield found
        finally:
            if devices:
                self.release(devices)
            self.release(manager)

    def query(self, dev, request=QUERY):
        # K618 requires a request before GET_FEATURE. No config writes.
        check(self.open(dev, 0), "open")
        try:
            packet = (byte * SIZE).from_buffer_copy(request)
            check(self.send(dev, 2, 6, packet, SIZE), "SET_FEATURE query")
            time.sleep(0.05)
            result = (byte * SIZE)(6)
            length = idx(SIZE)
            check(self.read(dev, 2, 6, result, c.byref(length)), "GET_FEATURE")
            return bytes(result[:length.value])
        finally:
            self.close(dev, 0)

    def write_brightness(self, dev, before, level):
        report = brightness_report(before, level)
        check(self.open(dev, 0), "open")
        try:
            packet = (byte * SIZE).from_buffer_copy(report)
            check(self.send(dev, 2, 6, packet, SIZE), "SET_FEATURE brightness")
        finally:
            self.close(dev, 0)

def config(data):
    if (len(data) not in (136, SIZE) or not data.startswith(QUERY[:8])
            or data[134:136] != b'\x5a\xa5' or any(data[136:])):
        raise ValueError(f"Unexpected response: {len(data)} bytes, prefix={data[:8].hex()}")
    return bytes(data[:136])

def parse(data):
    mode = config(data)[18]
    print(f"Configuration: {len(data)} bytes, mode={mode}")
    if 1 <= mode <= 21:
        print(f"Brightness field={data[66+2*(mode-1)]} (0..4 expected)")
    return mode

# The brightness capture proves byte 66 for effect 1. In the mode capture
# the adjacent parameter for effect 5 is at 75, suggesting brightness at 74.
OFFSETS = {1: 66, 5: 74}

def brightness_report(data, level):
    cfg = bytearray(config(data))
    offset = OFFSETS.get(cfg[18])
    if offset is None or cfg[offset] > 4 or level not in range(5):
        raise ValueError("Unsupported mode or brightness. No write.")
    cfg[1] = 0x04
    cfg[offset] = level
    return bytes(cfg).ljust(SIZE, b'\0')

def trial(hid, dev, restore_only=False):
    def current():
        return config(hid.query(dev))

    original = current()
    mode = parse(original)
    if mode not in OFFSETS:
        raise ValueError("Test supports modes 1 and 5 only.")
    offset = OFFSETS[mode]
    start = original[offset]
    if restore_only:
        if mode != 5 or start != 1:
            raise ValueError("Recovery requires mode 5 and level 1. No write.")
        if current() != original:
            raise RuntimeError("Settings changed; stopped before recovery.")
        hid.write_brightness(dev, original, 4)
        time.sleep(0.3)
        if current() != original[:offset] + b'\x04' + original[offset+1:]:
            raise RuntimeError("Recovery not verified. Check brightness on the keyboard.")
        print("Verified: mode 5, level 4.")
        return
    if start != 4:
        raise ValueError("Expected starting level 4. No write.")
    dim = original[:offset] + b'\x01' + original[offset+1:]
    if current() != original:
        raise RuntimeError("Settings changed; no write.")
    print(f"Testing mode {mode}: 4 -> 1 for 3 seconds -> 4. Keep USB connected.", flush=True)
    try:
        hid.write_brightness(dev, original, 1)
        time.sleep(0.3)
        state = current()
        if state != dim:
            raise RuntimeError("Dim level not confirmed. No other commands will be tried.")
        print("Readback: level 1 confirmed.", flush=True)
        time.sleep(3)
    finally:
        # Never replay a stale profile if the user or another app changed it.
        time.sleep(0.25)
        state = current()
        if state == dim:
            hid.write_brightness(dev, state, start)
            time.sleep(0.3)
            state = current()
        if state != original:
            changes = [i for i in range(len(state)) if state[i] != original[i]]
            raise RuntimeError(f"Settings differ at offsets {changes}. Stopped; check keyboard manually.")
        print("Verified: original 136 bytes match.")
    print("PASS: brightness 4 -> 1 -> 4 confirmed by device.")

# Physical matrix reconstructed from the K618RGB-PRO 2.0 (20231201)
# layout coordinates. Each pair is (USB keyboard usage, physical LED).
# Fn is internal to the firmware; usage 0 is reserved for its static LED.
ROWS = (
    [(41, 0)] + [(58+i, 12+6*i) for i in range(12)] + [(70,84),(71,90),(72,96)],
    list(zip([53,*range(30,40),45,46,42,73,74,75,83,84,85,86], range(1,122,6))),
    list(zip([43,20,26,8,21,23,28,24,12,18,19,47,48,49,76,77,78,95,96,97,87],
             range(2,123,6))),
    list(zip([57,4,22,7,9,10,11,13,14,15,51,52,40,92,93,94],
             [3,9,15,21,27,33,39,45,51,57,63,69,81,105,111,117])),
    list(zip([225,29,27,6,25,5,17,16,54,55,56,229,82,89,90,91,88],
             [4,10,16,22,28,34,40,46,52,58,64,82,94,106,112,118,124])),
    list(zip([224,227,226,44,230,0,101,228,80,81,79,98,99],
             [5,11,17,35,53,59,65,83,89,95,101,107,119])),
)
KEY_LED = {key: led for row in ROWS for key, led in row if key}
BASE = {led: ((0, 83, 238) if i < 3 else (255, 192, 0))
        for i, row in enumerate(ROWS) for key, led in row}
if len(BASE) != 104 or len(KEY_LED) != 103 or max(BASE) >= 126:
    raise RuntimeError("Invalid K618 layout")
# Live preview (not the saved 0x06 per-key bank). Experimental on K618.
FRAME = bytes.fromhex("06 08 00 00 01 00 7a 01")
IDENTITY = bytes.fromhex("06 82 01 00 01 00 06 00").ljust(SIZE, b'\0')
K618_ID = bytes.fromhex("03 00 00 00 00 6a")

def verify_model(reply):
    if (len(reply) not in (14, SIZE) or reply[:8] != IDENTITY[:8]
            or reply[8:14] != K618_ID or any(reply[14:])):
        raise ValueError(f"Unconfirmed K618-PRO identity (length={len(reply)}, "
                         f"prefix={reply[:14].hex()}); no lighting sent.")

# Six main physical rows. F-key spacing and the wider Tab key put the
# right edge of the blue field just after F6, 7 and Y respectively.
def usa_colors():
    red, white, blue = (245, 6, 12), (225, 230, 255), (0, 36, 192)
    canton = (7, 8, 7)
    stars = ({1, 3, 5}, {2, 4, 6}, {1, 3, 5})
    colors = {}
    for y, row in enumerate(ROWS):
        for x, (_, led) in enumerate(row):
            if y < len(canton) and x < canton[y]:
                colors[led] = white if x in stars[y] else blue
            else:
                colors[led] = red if y % 2 == 0 else white
    return colors

def texas_colors():
    # Physical left third: end at F5 / 7 / Y / H / B / Space.
    # A single star, using physical HID positions rather than typed letters.
    widths = (6, 8, 7, 7, 6, 4)
    star = {32, 20, 26, 8, 21, 23, 22, 7, 29, 25}  # 3 / QWERT / SD / Z,V
    blue, white, red = (0, 36, 192), (225, 230, 255), (245, 6, 12)
    colors = {}
    for y, row in enumerate(ROWS):
        for x, (key, led) in enumerate(row):
            if x < widths[y]:
                colors[led] = white if key in star else blue
            else:
                colors[led] = white if y < 3 else red
    return colors

USA = usa_colors()
TEXAS = texas_colors()
FLAGS = {'flag': BASE, 'usa': USA, 'texas': TEXAS}

class Lights:
    def __init__(self, colors=BASE):
        self.colors = colors
        self.held = set()
        self.fading = {}

    def event(self, usage, down, now):
        led = KEY_LED.get(usage)
        if led is None:
            return
        if down:
            self.held.add(led)
            self.fading.pop(led, None)
        elif led in self.held:
            self.held.remove(led)
            self.fading[led] = now

    def frame(self, now):
        data = bytearray(SIZE)
        data[:8] = FRAME
        for led, color in self.colors.items():
            gain = 1.0
            if led in self.held:
                gain = 0.16
            elif led in self.fading:
                t = min(1.0, max(0.0, (now-self.fading[led])/0.52))
                gain = 0.16 + 0.84*t*t*(3-2*t)
                if t >= 1:
                    del self.fading[led]
            pos = 8+led*3
            data[pos:pos+3] = bytes(round(channel*gain) for channel in color)
        return bytes(data)

@contextmanager
def keyboard_events(hid, dev, lights):
    # Non-exclusive, only the boot keyboard of this physical USB device.
    # No text translation, global event tap, disk log, or network access.
    cf = c.CDLL('/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation')
    io = c.CDLL('/System/Library/Frameworks/IOKit.framework/IOKit')
    def bind(lib, name, result, *args):
        f = getattr(lib, name)
        f.restype, f.argtypes = result, args
        return f
    ptr = c.c_void_p
    loc = hid.get(dev, 'LocationID')
    if not loc:
        raise RuntimeError("No wired LocationID; cannot isolate keyboard input.")
    cb_type = c.CFUNCTYPE(None, ptr, c.c_int, ptr, ptr)
    register = bind(io, 'IOHIDDeviceRegisterInputValueCallback', None, ptr, cb_type, ptr)
    schedule = bind(io, 'IOHIDDeviceScheduleWithRunLoop', None, ptr, ptr, ptr)
    unschedule = bind(io, 'IOHIDDeviceUnscheduleFromRunLoop', None, ptr, ptr, ptr)
    element = bind(io, 'IOHIDValueGetElement', ptr, ptr)
    page = bind(io, 'IOHIDElementGetUsagePage', c.c_uint32, ptr)
    usage = bind(io, 'IOHIDElementGetUsage', c.c_uint32, ptr)
    value_int = bind(io, 'IOHIDValueGetIntegerValue', c.c_long, ptr)
    loop = bind(cf, 'CFRunLoopGetCurrent', ptr)()
    mode = ptr.in_dll(cf, 'kCFRunLoopDefaultMode')
    run = bind(cf, 'CFRunLoopRunInMode', c.c_int, ptr, c.c_double, c.c_bool)
    @cb_type
    def changed(ctx, status, sender, value):
        if not status and value:
            el = element(value)
            if el and page(el) == 7:
                lights.event(usage(el), bool(value_int(value)), time.monotonic())

    with hid.devices(loc) as devices:
        keys = [d for d in devices if hid.get(d, 'LocationID') == loc
                and hid.get(d, 'PrimaryUsagePage') == 1 and hid.get(d,'PrimaryUsage') == 6
                and hid.get(d,'Transport') == 'USB'
                and (hid.get(d,'VendorID'),hid.get(d,'ProductID')) == WIRED
                and hid.get(d,'MaxFeatureReportSize') == 0]
        if len(keys) != 1:
            raise RuntimeError("Cannot isolate the wired keyboard. No RGB sent.")
        keydev = keys[0]
        check(hid.open(keydev, 0), "open")
        try:
            register(keydev, changed, None)
            schedule(keydev, loop, mode)
            try:
                def pump(seconds):
                    if run(mode, seconds, False) == 1:
                        raise RuntimeError("HID input loop unavailable.")
                yield pump
            finally:
                unschedule(keydev, loop, mode)
                register(keydev, cb_type(), None)
        finally:
            hid.close(keydev, 0)
            lights.held.clear()
            lights.fading.clear()

def run_frames(send, pump, lights, demo):
    start = time.monotonic()
    # Demonstrate Q, then A without opening the input interface.
    events = iter([(1.4,20,True),(2.2,20,False),(3.5,4,True),(4.3,4,False)])
    pending = next(events)
    while True:
        now = time.monotonic()
        if demo and now-start >= 6:
            break
        if demo:
            while pending and now-start >= pending[0]:
                _, key, pressed = pending
                lights.event(key, pressed, now)
                pending = next(events, None)
        send(lights.frame(now))
        # 25 fps while animating, 10 fps idle. Never write stored LED frames.
        period = 0.04 if lights.fading else 0.10
        pump(max(0.001, period - (time.monotonic()-now)))

def flag(hid, dev, demo, colors=BASE):
    verify_model(hid.query(dev, IDENTITY))
    before = config(hid.query(dev))
    lights = Lights(colors)
    print(f"K618 PRO: mode {before[18]}. Live RGB trial; no profile writes.", flush=True)
    @contextmanager
    def timer():
        yield time.sleep
    with (timer() if demo else keyboard_events(hid, dev, lights)) as pump:
        check(hid.open(dev, 0), "open")
        def send(frame):
            if len(frame) != SIZE or not frame.startswith(FRAME):
                raise ValueError("Not a live LED frame")
            buf = (byte * SIZE).from_buffer_copy(frame)
            check(hid.send(dev, 2, 6, buf, SIZE), "live RGB")
        try:
            print("6s: watch Q, then A." if demo else "Reactive lighting active. Ctrl+C to stop.", flush=True)
            run_frames(send, pump, lights, demo)
        except KeyboardInterrupt:
            print("Stopping stream.")
        finally:
            hid.close(dev, 0)
    time.sleep(0.6)
    if config(hid.query(dev)) != before:
        raise RuntimeError("Configuration changed. No restore write attempted.")
    print("USB stream ended. Original 136 config bytes verified. Check LEDs visually.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('action', nargs='?', default='scan', choices=['scan','read','test','restore-5',*FLAGS,
                                 *(name + '-test' for name in FLAGS)],
                        help='flag: Ukraine, usa: United States, texas: Lone Star. Add -test for a six-second preview without keyboard input.')
    args = parser.parse_args()
    hid = HID()
    with hid.devices() as targets:
        if len(targets) != 1:
            raise RuntimeError(f"Expected one matching wired interface; found {len(targets)}. No commands sent.")
        if args.action == 'read':
            parse(hid.query(targets[0]))
        elif args.action in ('test', 'restore-5'):
            trial(hid, targets[0], args.action == 'restore-5')
        elif args.action != 'scan':
            name = args.action.removesuffix('-test')
            flag(hid, targets[0], args.action.endswith('-test'), FLAGS[name])

if __name__ == '__main__':
    try:
        main()
    except (RuntimeError, ValueError, OSError) as exc:
        sys.exit(str(exc))
