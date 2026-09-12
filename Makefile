.PHONY: check format format-check lint test

format:
	stylua lua tests

format-check:
	stylua --check lua tests

lint:
	luacheck lua tests

test:
	nvim --headless -u NONE -i NONE --cmd 'set rtp^=.' -l tests/xcode_spec.lua

check: format-check lint test
