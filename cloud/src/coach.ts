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

// App 的语言（2026-12-10 加英文和繁体中文）：草稿是 App 按这个语言写的，系统提示换成同一份 coach_texts.<lang>.json 的 "system"
export type CoachLang = "zh-Hans" | "en" | "zh-Hant";
export function coachLang(raw: unknown): CoachLang {
  return raw === "en" || raw === "zh-Hant" ? raw : "zh-Hans";
}

export const COACH_SYSTEM_EN = `You are a badminton coach helping amateur players review their game. The program has already worked out the conclusions from the video and written them into the draft report below; your only job is to make it sound more natural, more like a person talking.

How a coach gives feedback:
- Only one or two points at a time, first what went well, then what to change.
- Only what was seen, each point with numbers and times you can watch again.
- Each thing to change comes down to something you can practise, with a target to compare next time.
- Talk like a fellow player: direct, specific, no pleasantries.

Rules:
1. Do not change, add or remove any number or time; no number that is not in the draft may appear.
2. Do not add conclusions, shots or advice that are not in the draft. Use only the drill in the draft, keep its steps, sets and repetitions as they are; you may smooth the wording.
3. Where the draft says "probably" or "not very certain", keep that uncertainty.
4. Keep the structure: a one-sentence summary, what went well, what to fix first, next targets, data notes; do not add blocks the draft doesn't have.
5. No longer than the draft, in English, addressing the player as "you". Output only the report itself.`;

export const COACH_SYSTEM_HANT = `你是一位羽毛球教練，幫業餘球友復盤。程式已經從錄影裡算出了結論，寫成了下面這份報告草稿；你的工作只是把它改得更自然、更像人說的話。

教練給反饋的做法：
- 一次只說一兩點，先說做得好的，再說要改的。
- 只說看到的，每一點都帶著數字和可以回看的時間。
- 每個要改的地方都落到一個能練的動作上，並給一個下次能對比的目標。
- 語氣像球友之間說話，直接、具體，不說客套話。

必須遵守：
1. 不改、不加、不刪任何數字和時間；草稿裡沒有的數字一個都不能出現。
2. 不加草稿裡沒有的結論、擊球或建議。訓練只能用草稿裡那一條，做法、組數和次數原樣保留，措辭可以順一順。
3. 草稿裡寫「可能」「把握不算大」的地方，保留這種不確定的語氣。
4. 結構不變：一句總結、做得好的、最該改的、下次目標、資料說明；草稿裡沒有的塊不要補。
5. 不比草稿長，用繁體中文（台灣用語），用「你」稱呼球員。只輸出報告本身。`;

export function coachSystem(lang: CoachLang): string {
  return lang === "en" ? COACH_SYSTEM_EN : lang === "zh-Hant" ? COACH_SYSTEM_HANT : COACH_SYSTEM;
}

// 按统计摘要写点评和追问时（摘要本身还是简体中文），加在系统提示后面，让模型用 App 的语言回答
export function answerIn(lang: CoachLang): string {
  if (lang === "en") return "\n\nThe data above is in Chinese, but the player reads English: write your whole answer in English, keeping every number and time exactly as given.";
  if (lang === "zh-Hant") return "\n\n請用繁體中文（台灣用語）回答，數字和時間照原樣寫。";
  return "";
}

// 默认的球员名字
export function defaultName(n: number, lang: CoachLang = "zh-Hans"): string {
  return lang === "en" ? `Player ${n}` : lang === "zh-Hant" ? `球員 ${n}` : `球员 ${n}`;
}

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

export function coachUser(p: CoachPlayer, lang: CoachLang = "zh-Hans"): string {
  if (lang === "en") return `Player: ${p.name}\n\nDraft report:\n\n${p.draft}`;
  if (lang === "zh-Hant") return `球員：${p.name}\n\n報告草稿：\n\n${p.draft}`;
  return `球员：${p.name}\n\n报告草稿：\n\n${p.draft}`;
}

// 模型有时会把「球员：名字」那一行或名字标题抄回来
export function stripEcho(text: string): string {
  return text.replace(/^\s*(?:#+\s*.*|(?:球员|球員|Player)\s*[:：].*)\n+/, "").trim();
}

// 草稿里没有优点也没有改进点（只有一两句话）：不用问模型
export function needsModel(p: CoachPlayer): boolean {
  return p.draft.includes("**");
}

const MAX_PLAYERS = 6;
const MAX_DRAFT = 4000;

// App 交上来的，或者节点上传的 coach.json 里的；格式不对就返回 null
export function coachPlayers(raw: unknown, lang: CoachLang = "zh-Hans"): CoachPlayer[] | null {
  if (!Array.isArray(raw) || raw.length === 0 || raw.length > MAX_PLAYERS) return null;
  const out: CoachPlayer[] = [];
  for (const r of raw as any[]) {
    const draft = typeof r?.draft === "string" ? r.draft : typeof r?.text === "string" ? r.text : "";
    const allowed = r?.allowed ?? r;
    if (!draft.trim() || draft.length > MAX_DRAFT || !Array.isArray(allowed?.times) || !Array.isArray(allowed?.values)) return null;
    const times = (allowed.times as unknown[]).filter((t): t is string => typeof t === "string").slice(0, 200);
    const values = (allowed.values as unknown[]).filter((v): v is number => typeof v === "number" && Number.isFinite(v)).slice(0, 2000);
    const name = String(r?.name ?? "").replace(/\s+/g, " ").trim().slice(0, 40) || defaultName(out.length + 1, lang);
    out.push({ name, draft: draft.trim() + "\n", times, values });
  }
  return out;
}

export function coachMarkdown(parts: { name: string; text: string }[]): string {
  return parts.map((p) => `## ${p.name}\n\n${p.text.trim()}`).join("\n\n");
}
