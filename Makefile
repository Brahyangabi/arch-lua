LUA ?= lua

.PHONY: test plan eval check options clean

test:
	$(LUA) tests/run.lua

plan:
	$(LUA) bin/arch-lua plan

eval:
	$(LUA) bin/arch-lua eval

check:
	$(LUA) bin/arch-lua check

options:
	$(LUA) bin/arch-lua options

# syntax check every Lua file without running it
syntax:
	@for f in $$(git ls-files '*.lua'); do $(LUA) -e "assert(loadfile('$$f'))" || exit 1; done; \
		echo "all files parse"
