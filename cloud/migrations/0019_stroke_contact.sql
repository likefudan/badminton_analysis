-- 击球类型标注多记一样：真正击球的那一帧（视频帧号）。页面上逐帧翻到球拍碰到球的那一帧点一下；没点就是 NULL。
ALTER TABLE stroke_labels ADD COLUMN contact_frame INTEGER;
