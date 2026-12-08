-- App Store 审核员（演示）账号：App 里「演示账号登录」用邮箱 + 密码登录（密码由超级管理员在网站设置页生成，库里只存哈希，
-- 放在 settings 表 key = 'review_demo'）。演示账号是只读的普通用户，而且只看得到超级管理员勾了「给审核员看」的录像，
-- 看不到别的真人录像。
ALTER TABLE users ADD COLUMN demo INTEGER NOT NULL DEFAULT 0;
ALTER TABLE videos ADD COLUMN demo INTEGER NOT NULL DEFAULT 0;
