-- ta-whiteboard の表（控え）
-- server/main.lua が起動したときに同じ定義で自動で作るので、手で流さなくてよい
-- 1.0 の表に mount の列が無いときは、起動時に ALTER TABLE で足す（前からあるボードは脚付き 'stand' になる）

CREATE TABLE IF NOT EXISTS ta_whiteboards (
    id INT UNSIGNED NOT NULL AUTO_INCREMENT,
    owner_cid VARCHAR(64) NOT NULL,
    owner_name VARCHAR(64) NOT NULL,
    mount VARCHAR(8) NOT NULL DEFAULT 'stand', -- 'stand'（脚付き）か 'wall'（壁掛け）
    x DOUBLE NOT NULL,
    y DOUBLE NOT NULL,
    z DOUBLE NOT NULL,
    heading DOUBLE NOT NULL,
    image MEDIUMTEXT NULL,
    version INT UNSIGNED NOT NULL DEFAULT 0,
    created_at TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_at TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
    PRIMARY KEY (id),
    KEY owner_cid (owner_cid)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
