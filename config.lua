Config = {}

-- アイテム（ox_inventory の items.lua に install/ox_inventory-items.lua の定義を貼る）
-- 使うと置く場所を選ぶ画面になる。片付けるとアイテムに戻る
Config.Item = 'ta_whiteboard'

-- モデル（stream/ の ta_whiteboard.ydr・ta_whiteboard_wall.ydr と ta_whiteboard.ytyp）
Config.Model = `ta_whiteboard`          -- 脚付き（床に置く）
Config.WallModel = `ta_whiteboard_wall` -- 壁掛け（置く画面で G を押して切り替える）

-- 書く面（モデルの原点から見た位置・m）。正面は -Y
-- 脚付きの原点は床の中心。blender/PARTS.md の板面（x -0.88〜0.88・z 0.96〜1.84・y -0.010）より 2 mm 手前に絵を貼る
Config.Surface = { halfWidth = 0.88, bottom = 0.96, top = 1.84, y = -0.012 }
-- 壁掛けの原点は壁の面・板の中心。板面は壁から 3.2 cm 手前（y -0.032）。絵はその 2 mm 手前
Config.WallSurface = { halfWidth = 0.88, bottom = -0.44, top = 0.44, y = -0.034 }
-- 壁掛けの外形（枠・ペントレーまで含む）。掛けられるかの確かめと、壁掛けどうしの間隔に使う
Config.WallBox = { halfWidth = 0.904, bottom = -0.506, top = 0.464, depth = 0.103 }

-- 絵の大きさ（px）。板と同じ 2:1
Config.ImageWidth = 1536
Config.ImageHeight = 768

-- 板に貼るときの解像度（px）。大きいほどきれいだが重い。2:1 にする
Config.DuiWidth = 1024
Config.DuiHeight = 512

-- 置ける数
Config.MaxPerPlayer = 3   -- 1 人（キャラクター）が置ける数
Config.MaxTotal = 50      -- サーバー全体

-- 置くとき
Config.Place = {
    maxDistance = 4.0,     -- 自分から置き場所までの距離（m）
    rotateStep = 5.0,      -- ホイール・矢印キー 1 回で回す角度
    minSpacing = 1.2,      -- ほかのボードとの間を最低これだけ空ける（m。板の中心どうし）
    wallGap = 0.05,        -- 同じ壁に並べる壁掛けどうしは、枠と枠の間をこれだけ空ければよい（m）
    wallMaxTilt = 0.2,     -- 壁の傾きの上限（当たった面の向きの上下成分。0 で垂直の壁だけ）
    wallFlatness = 0.06,   -- 板の四隅で、壁がこれより凸凹していたら掛けない（m）
}

-- 見え方
Config.ViewDistance = 30.0   -- 絵が見える距離（m）。これより遠いと白い板に見える
Config.MaxRendered = 8       -- 同時に絵を描くボードの数（近い順）
Config.SpawnDistance = 80.0  -- モデルを出す距離（m）

-- さわる距離（ox_target）
Config.InteractDistance = 2.5

-- 書いているあいだの鍵。この時間（秒）クライアントから合図が無ければ外す（落ちた・固まったとき）
Config.EditTimeout = 60

-- 保存の上限（data URI の文字数）。超えた絵は受け取らない
Config.MaxImageChars = 3000000

-- 絵を送る速さ（バイト/秒。TriggerLatent〜Event に渡す）
Config.TransferBps = 400000

-- 書き込み画面
Config.Editor = {
    widths = { min = 2, max = 40, default = 6 },          -- ペンの太さ（px・絵の大きさで）
    textSizes = { min = 16, max = 120, default = 40 },     -- 文字の大きさ（px）
    -- 定番の 12 色
    colors = {
        '#1b1b1f', '#5f6368', '#d93025', '#f28b82', '#e8710a', '#f9ab00',
        '#188038', '#81c995', '#1a73e8', '#8ab4f8', '#9334e6', '#795548',
    },
    recentColors = 6,  -- 最近使った色を何色まで残すか
    maxHistory = 200,  -- 元に戻せる操作の数
}

-- 管理者（/wbadmin で一覧と片付け。人のボードも片付けられる）
Config.AdminAce = 'taWhiteboard.admin'
Config.AdminCommand = 'wbadmin'
