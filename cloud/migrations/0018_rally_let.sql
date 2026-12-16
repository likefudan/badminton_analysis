-- 回合标注多一种：let = 无效回合（要重发球）。照样是回合、击球照算，但没有输赢、不计分。
-- SQLite 改不了 CHECK，只能建新表、拷过去、换名字。
CREATE TABLE rally_labels_new (
  video_id TEXT NOT NULL REFERENCES videos (id) ON DELETE CASCADE,
  frame INTEGER NOT NULL,        -- 这个回合最后一拍的视频帧号（页面上看到的那一版 points.json 里的）
  winner TEXT NOT NULL CHECK (winner IN ('near', 'far', 'none', 'let')),  -- none：不算回合（把球打回去、热身）；let：无效回合
  note TEXT NOT NULL DEFAULT '',
  updated_at TEXT NOT NULL,
  PRIMARY KEY (video_id, frame)
);
INSERT INTO rally_labels_new (video_id, frame, winner, note, updated_at)
  SELECT video_id, frame, winner, note, updated_at FROM rally_labels;
DROP TABLE rally_labels;
ALTER TABLE rally_labels_new RENAME TO rally_labels;
