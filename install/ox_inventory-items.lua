-- ox_inventory/data/items.lua の return { ... } の中に足す
-- 画像は install/whiteboard.png を ox_inventory/web/images/ta_whiteboard.png に置く

['ta_whiteboard'] = {
    label = 'ホワイトボード',
    weight = 8000,
    stack = false,
    close = true,
    consume = 0, -- 置いたときにサーバーが1個減らす（ここで減らすと2個減る）
    description = 'どこにでも置けるホワイトボード。使うと置く場所を選べる',
    client = {
        event = 'ta-whiteboard:client:use',
    },
},
