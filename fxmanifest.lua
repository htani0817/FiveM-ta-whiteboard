fx_version 'cerulean'
game 'gta5'
lua54 'yes'

name 'ta-whiteboard'
description 'Whiteboard you can place on the floor or hang on a wall and draw on; drawings are saved and shown on the board'
author 'Tani'
version '1.1.0'

ui_page 'html/index.html'

files {
    'html/index.html',
    'html/style.css',
    'html/app.js',
    'html/board.html',
    'stream/ta_whiteboard.ytyp'
}

-- 自作モデル（脚付きと壁掛けの ydr）は stream/ に置けば自動で読まれる。ytyp（2 つ分）はここで登録する
data_file 'DLC_ITYP_REQUEST' 'stream/ta_whiteboard.ytyp'

shared_scripts {
    '@ox_lib/init.lua',
    'config.lua',
    'shared/mount.lua'
}

client_scripts {
    'client/main.lua'
}

server_scripts {
    '@oxmysql/lib/MySQL.lua',
    'server/main.lua'
}

-- ここに書いた依存はクライアントでも確かめられる。サーバーだけのリソースは書かない
dependencies {
    'ox_lib',
    'oxmysql',
    'qbx_core',
    'ox_inventory',
    'ox_target'
}
