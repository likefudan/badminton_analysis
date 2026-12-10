// 追问时交给模型的训练库：球友问「怎么练」时从这里挑，不让模型自己编训练。
// 内容直接读 src/badminton/ 下的两个文件（报告用的也是它们），所以那两个文件改了网站也要重新发布
// （.github/workflows/deploy-cloud.yml 的 paths 里有它们）。
import drills from "../../src/badminton/coach_drills.json" with { type: "json" };
import texts from "../../src/badminton/coach_texts.json" with { type: "json" };

interface Drill {
  id: string; name: string; category: string; findings: string[]; formats: string[]; people: string; equipment: string;
  steps: string[]; volume: string; cues: string[]; standard: string;
}

function drillLine(d: Drill): string {
  const rules = texts.rules as unknown as Record<string, [string, ...unknown[]]>;
  const fixes = d.findings.map((f) => rules[f]?.[0]).filter(Boolean).join("、");
  const steps = d.steps.map((s) => s.replace(/。$/, "")).join("，");
  const lv = (drills.levels as Record<string, { easier: string; harder: string; beginner?: boolean }>)[d.id];
  const levels = lv ? `入门${lv.beginner === false ? "不用这条；刚过入门的" : ""}：${lv.easier}熟练：${lv.harder}` : "";
  return `- 「${d.name}」（${d.category}；${d.formats.join("、")}；${d.people}；${d.equipment}）${fixes ? `针对：${fixes}。` : ""}做法：${steps}。量：${d.volume}。要点：${d.cues.join("；")}。达标：${d.standard}。${levels}`;
}

// 每条规则的常见原因和自查：问「为什么会这样」时用
function causeLine(rule: string): string {
  const rules = texts.rules as unknown as Record<string, [string, ...unknown[]]>;
  const causes = (texts.causes as Record<string, string[]>)[rule].join("；");
  return `- ${rules[rule][0]}。常见原因：${causes}。自查：${(texts.check as Record<string, string>)[rule]}`;
}

export const COACH_KNOWLEDGE = `【训练库】
球友问怎么练、练什么、怎么改时，从下面的训练里挑一到两条最对症的，说出训练的名字、怎么做、做多少和达标标准；不要自己编训练，训练库里没有对症的就直说没有。训练库里的数字（组数、个数、达标标准）是训练本身的，可以照用，不要把它们说成这场比赛的统计。单打、双打只挑标了对应形式的。

球友没说自己的水平时按训练的原样说；说了是新手、刚学，用「入门」的做法；说了常打比赛或觉得太容易，用「熟练」的做法。

球友问为什么会这样、问题出在哪时，从下面「常见原因和自查」里对应的那一条说起：原因只是可能，要说成可能，并请他按自查的办法回看录像确认；不要说成程序已经看到了原因。

${texts.principles}

常见原因和自查：
${Object.keys(texts.causes).map(causeLine).join("\n")}

训练：
${(drills.drills as Drill[]).map(drillLine).join("\n")}`;
