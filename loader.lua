-- публикуй этот файл. он не содержит код снайпера, только ключ и расшифровку.
-- sniper.enc хост отдельно (приватный репо / raw-ссылка), не рядом с исходником.
local URL = "https://raw.githubusercontent.com/lambyy0o8-cmyk/sniper/main/his.enc"
local KEY = "y8TkNxIQLIjiccrATtL1uB3EHuqCp6y88zfxrurDyAw=" -- base64, 32 байта

local function xorDecode(data, keyB64)
    local key = (crypt and crypt.base64decode or base64decode)(keyB64)
    local out = buffer.create(#data)
    for i = 1, #data do
        buffer.writeu8(out, i - 1, bit32.bxor(string.byte(data, i), string.byte(key, (i - 1) % #key + 1)))
    end
    return buffer.tostring(out)
end

local body = game:HttpGet(URL, true)
local bytecode
if crypt and crypt.decrypt then
    -- если у экзекутора есть crypt.decrypt (обычно AES) — используй его вместо XOR,
    -- так гораздо сильнее; в этом шаблоне оставлен портируемый XOR-вариант
    bytecode = xorDecode(body, KEY)
else
    bytecode = xorDecode(body, KEY)
end
loadstring(bytecode)()
