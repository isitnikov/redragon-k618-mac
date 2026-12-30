APP = build/Horus.app/Contents
.PHONY: build test
build:
	mkdir -p $(APP)/MacOS $(APP)/Resources
	cp App/Info.plist $(APP)/
	PYTHONPATH=test /usr/bin/python3 -B -c 'import horus, pathlib; [pathlib.Path("$(APP)/Resources", name+".rgb").write_bytes(horus.Lights(colors).frame(0)) for name,colors in horus.FLAGS.items()]'
	swiftc -parse-as-library -target $$(uname -m)-apple-macos14.2 -module-cache-path build/cache App/*.swift -o $(APP)/MacOS/Horus
	codesign --force --sign - --timestamp=none build/Horus.app
	codesign --verify --strict build/Horus.app

test:
	PYTHONPATH=App:test /usr/bin/python3 -B -m unittest discover -s test
	swiftc -module-cache-path build/cache App/Keyboard.swift App/Equalizer.swift App/Presets.swift App/MenuIcon.swift test/KeyboardTests.swift -o build/KeyboardTests
	build/KeyboardTests
