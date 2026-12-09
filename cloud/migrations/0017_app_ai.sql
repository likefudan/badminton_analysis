-- App 里的云端 AI 报告是「测试功能」：要超级管理员单独给某个账号开（和批准成为网站成员无关，等批准的账号也能开）。
ALTER TABLE users ADD COLUMN app_ai INTEGER NOT NULL DEFAULT 0;
