local H = require("harness")
local sha = require("lib.sha256")
local Json = require("lib.json")

local vectors = {
  [""] = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
  ["abc"] = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
  ["The quick brown fox jumps over the lazy dog"] =
    "d7a8fbb307d7809469ca9abcb0082e4f8d5651e46d3cdb762d02d0bf37c9e592",
  [string.rep("a", 1000000)] =
    "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0",
}

H.describe("sha256", function()
  for input, expected in pairs(vectors) do
    H.it("matches the published digest for " .. (#input > 20 and ("len " .. #input) or string.format("%q", input)),
      function()
        H.eq(sha.hex(input), expected)
      end)
  end

  H.it("hashes the padding boundaries correctly", function()
    -- lengths that straddle the 64-byte block are where padding bugs live
    local seen = {}
    for _, n in ipairs({ 55, 56, 57, 63, 64, 65, 119, 120 }) do
      local h = sha.hex(string.rep("x", n))
      H.ok(#h == 64, "hash length")
      H.ok(not seen[h], "distinct hash for length " .. n)
      seen[h] = true
    end
  end)

  H.it("is stable across calls", function()
    H.eq(sha.hex("determinism"), sha.hex("determinism"))
  end)
end)

H.describe("json", function()
  H.it("round-trips nested data", function()
    local value = {
      host = "desktop",
      n = 42,
      ok = true,
      list = { "a", "b" },
      nested = { x = { y = 1 } },
    }
    H.eq(Json.decode(Json.encode(value)), value)
  end)

  H.it("emits sorted keys, so output is byte-stable", function()
    H.eq(Json.encode({ b = 1, a = 2 }), '{"a":2,"b":1}')
    H.eq(Json.encode({ z = 1 }), Json.encode({ z = 1 }))
  end)

  H.it("keeps empty lists and empty attrsets apart", function()
    H.eq(Json.encode(Json.array()), "[]")
    H.eq(Json.encode({}), "{}")
    H.eq(Json.encode(Json.array({ 1, 2 })), "[1,2]")
  end)

  H.it("escapes strings and handles unicode", function()
    H.eq(Json.decode('"a\\nb"'), "a\nb")
    H.eq(Json.decode('"\\u00e9"'), "é")
    H.eq(Json.encode("quo\"te"), '"quo\\"te"')
  end)

  H.it("encodes null explicitly", function()
    H.eq(Json.encode({ v = Json.null }), '{"v":null}')
  end)

  H.it("pretty printing is stable", function()
    H.eq(Json.encode({ a = { b = 1 } }, { indent = 2 }), '{\n  "a": {\n    "b": 1\n  }\n}')
  end)

  H.it("rejects garbage", function()
    H.raises(function() Json.decode("{") end, "json:")
    H.raises(function() Json.decode('{"a":1} x') end, "trailing garbage")
    H.raises(function() Json.decode('"\\q"') end, "bad escape")
  end)

  H.it("refuses to encode functions", function()
    H.raises(function() Json.encode({ f = function() end }) end, "cannot encode a function")
  end)
end)
