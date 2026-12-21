local sha256 = require("tools.sha256")

describe("tools.sha256", function()
  it("空串与 abc 的摘要符合标准向量", function()
    assert.are.equal("e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", sha256.hex(""))
    assert.are.equal("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", sha256.hex("abc"))
  end)

  it("跨 64 字节分块边界的输入摘要符合标准向量", function()
    assert.are.equal(
      "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1",
      sha256.hex("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq")
    )
  end)
end)
