local core = require("core")

run("sha256 known vectors", function()
    assert_eq(core.to_hex(core.sha256("abc")),
        "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    assert_eq(core.to_hex(core.sha256("")),
        "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    assert_eq(core.to_hex(core.sha256(
        "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq")),
        "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
end)

run("hmac-sha256 RFC 4231 vectors", function()
    assert_eq(core.to_hex(core.hmac(string.rep("\11", 20), "Hi There")),
        "b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7")
    assert_eq(core.to_hex(core.hmac("Jefe",
        "what do ya want for nothing?")),
        "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843")
end)

run("hex round-trip and rejection", function()
    assert_eq(core.from_hex(core.to_hex("hello\0world")), "hello\0world")
    assert_eq(core.from_hex("zz"), nil)
    assert_eq(core.from_hex("abc"), nil)
    assert_eq(core.from_hex(nil), nil)
end)

run("password record verify / reject", function()
    local rec = core.make_password_record("hunter2", "salt123456789012",
        nil, 100)
    assert_true(core.verify_password("hunter2", rec))
    assert_true(not core.verify_password("hunter3", rec))
    assert_true(not core.verify_password("hunter2", nil))
    assert_true(not core.verify_password("hunter2", {}))
end)

run("password record does not contain password", function()
    local rec = core.make_password_record("secretpw", "salt123456789012",
        nil, 10)
    assert_true(not string.find(rec.hash, "secretpw", 1, true))
    assert_true(not string.find(rec.salt, "secretpw", 1, true))
end)

run("different salts give different hashes", function()
    local a = core.make_password_record("pw", "saltAAAAAAAAAAAA", nil, 10)
    local b = core.make_password_record("pw", "saltBBBBBBBBBBBB", nil, 10)
    assert_true(a.hash ~= b.hash)
end)

run("secure_eq", function()
    assert_true(core.secure_eq("abc", "abc"))
    assert_true(not core.secure_eq("abc", "abd"))
    assert_true(not core.secure_eq("abc", "abcd"))
    assert_true(not core.secure_eq(nil, "abc"))
end)
