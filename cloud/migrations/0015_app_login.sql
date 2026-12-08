-- iPhone App：通过 Apple 登录、App 用的登录令牌、在 App 里删除账号、手机上分析完只传结果。
-- Apple 可能给中继邮箱，名字只在第一次登录时给，所以用 Apple 的 sub（每个 App 固定不变）来认人。
-- 成员仍然以邮箱为主键：第一次用 Apple 登录时按 Apple 给的邮箱建成员或接上已有的成员，以后按 sub 找。
ALTER TABLE users ADD COLUMN apple_sub TEXT;
CREATE UNIQUE INDEX users_apple_sub ON users (apple_sub) WHERE apple_sub IS NOT NULL;
-- 删除账号时要向 Apple 撤销授权（App Store 要求）：登录时用授权码换来的 refresh token 存在这里。
-- 没有配置 Apple 的密钥（APPLE_TEAM_ID / APPLE_KEY_ID / APPLE_PRIVATE_KEY）时一直是空的。
ALTER TABLE users ADD COLUMN apple_refresh_token TEXT;

-- 会话分两种：web = 浏览器 cookie（30 天），app = App 用 Authorization: Bearer 带的令牌（90 天，用着就续期）。
-- provider：这次是用什么登录的（google / apple）。
ALTER TABLE sessions ADD COLUMN kind TEXT NOT NULL DEFAULT 'web';
ALTER TABLE sessions ADD COLUMN provider TEXT NOT NULL DEFAULT 'google';

-- 录像从哪里来：mac = 传原片给 Mac 分析（以前的都是）；device = 在手机上分析完，只传结果，没有原片
ALTER TABLE videos ADD COLUMN source TEXT NOT NULL DEFAULT 'mac';
