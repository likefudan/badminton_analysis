// 教练报告（每位球员一份短报告）：让模型把程序写好的草稿改得自然，改完核对数字，对不上就用草稿。
// 系统提示和 src/badminton/coach_texts.json 的 "system" 一字不差（test/models.test.mjs 会核对），
// 数字校验和 coach_report.py 的 check_numbers 是同一套规则（test/coach.test.mjs 用 Python 导出的例子核对）。

export const COACH_SYSTEM = `你是一位羽毛球教练，帮业余球友复盘。程序已经从录像里算出了结论，写成了下面这份报告草稿；你的工作只是把它改得更自然、更像人说的话。

教练给反馈的做法：
- 一次只说一两点，先说做得好的，再说要改的。
- 只说看到的，每一点都带着数字和可以回看的时间。
- 每个要改的地方都落到一个能练的动作上，并给一个下次能对比的目标。
- 语气像球友之间说话，直接、具体，不说客套话。

必须遵守：
1. 不改、不加、不删任何数字和时间；草稿里没有的数字一个都不能出现。
2. 不加草稿里没有的结论、击球或建议。训练只能用草稿里那一条，做法、组数和次数原样保留，措辞可以顺一顺。
3. 草稿里写「可能」「把握不算大」的地方，保留这种不确定的语气。
4. 结构不变：一句总结、做得好的、最该改的、下次目标、数据说明；草稿里没有的块不要补。
5. 不比草稿长，用简体中文，用「你」称呼球员。只输出报告本身。`;

export interface CoachPlayer {
  name: string;
  draft: string; // 模板报告
  times: string[]; // 可以出现的时间，如 "6:12"
  values: number[]; // 可以出现的数字
}

const TIME = /(?<![\d.:])(\d{1,3}):(\d{2})(?![\d:])/g;
const NUM = /(?<![\d.])\d+(?:\.\d+)?/g;

// 全角数字先变成半角再找（Python 的 \d 认全角数字）
export function numbersIn(text: string): { times: string[]; numbers: string[] } {
  const t = text.replace(/[０-９]/g, (c) => String.fromCharCode(c.charCodeAt(0) - 0xfee0));
  return { times: t.match(TIME) ?? [], numbers: t.replace(TIME, " ").match(NUM) ?? [] };
}

// 文字里来源不明的数字和时间；空数组就是通过。数字按文字里写的小数位数比：清单里有一个四舍五入后相同的就算对上。
export function checkNumbers(text: string, times: string[], values: number[]): string[] {
  const seen = numbersIn(text);
  const bad = seen.times.filter((t) => !times.includes(t));
  for (const tok of seen.numbers) {
    const digits = tok.includes(".") ? tok.split(".")[1].length : 0;
    const shown = Number(tok).toFixed(digits);
    if (!values.some((v) => sameShown(v, digits, shown))) bad.push(tok);
  }
  return bad;
}

// toFixed 遇到正好一半时进位，Python 取偶数；正好一半时两种都算对上
function sameShown(v: number, digits: number, shown: string): boolean {
  if (v.toFixed(digits) === shown) return true;
  const scaled = Math.abs(v) * 10 ** digits;
  if (scaled - Math.floor(scaled) !== 0.5) return false;
  return (Math.sign(v) * Math.floor(scaled) / 10 ** digits).toFixed(digits) === shown;
}

export function coachUser(p: CoachPlayer): string {
  return `球员：${p.name}\n\n报告草稿：\n\n${p.draft}`;
}

// 草稿里没有优点也没有改进点（只有一两句话）：不用问模型
export function needsModel(p: CoachPlayer): boolean {
  return p.draft.includes("**");
}

const MAX_PLAYERS = 6;
const MAX_DRAFT = 4000;

// App 交上来的，或者节点上传的 coach.json 里的；格式不对就返回 null
export function coachPlayers(raw: unknown): CoachPlayer[] | null {
  if (!Array.isArray(raw) || raw.length === 0 || raw.length > MAX_PLAYERS) return null;
  const out: CoachPlayer[] = [];
  for (const r of raw as any[]) {
    const draft = typeof r?.draft === "string" ? r.draft : typeof r?.text === "string" ? r.text : "";
    const allowed = r?.allowed ?? r;
    if (!draft.trim() || draft.length > MAX_DRAFT || !Array.isArray(allowed?.times) || !Array.isArray(allowed?.values)) return null;
    const times = (allowed.times as unknown[]).filter((t): t is string => typeof t === "string").slice(0, 200);
    const values = (allowed.values as unknown[]).filter((v): v is number => typeof v === "number" && Number.isFinite(v)).slice(0, 2000);
    const name = String(r?.name ?? "").replace(/\s+/g, " ").trim().slice(0, 40) || `球员 ${out.length + 1}`;
    out.push({ name, draft: draft.trim() + "\n", times, values });
  }
  return out;
}

export function coachMarkdown(parts: { name: string; text: string }[]): string {
  return parts.map((p) => `## ${p.name}\n\n${p.text.trim()}`).join("\n\n");
}
