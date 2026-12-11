// 教练报告的数字校验：和 Python（coach_report.check_numbers）对同一批例子的结论要一样。
// 例子是 scripts/export_golden_coach.py 导出的，App 的 Swift 测试用的也是这个文件。要 Node 能直接读 .ts（22.18 以上）。
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { COACH_SYSTEM, COACH_SYSTEM_EN, COACH_SYSTEM_HANT, coachLang, coachSystem, stripEcho, defaultName, checkNumbers, coachPlayers, coachUser, needsModel, coachMarkdown } from "../src/coach.ts";

const read = (p) => readFileSync(new URL(p, import.meta.url), "utf8");
const golden = JSON.parse(read("../../ios/AnalysisKit/Tests/AnalysisKitTests/Fixtures/coach.json"));

test("系统提示和 coach_texts.json 一字不差", () => {
  assert.equal(COACH_SYSTEM, JSON.parse(read("../../src/badminton/coach_texts.json")).system);
});

test("英文、繁体系统提示和 coach_texts.<lang>.json 一字不差", () => {
  assert.equal(COACH_SYSTEM_EN, JSON.parse(read("../../src/badminton/coach_texts.en.json")).system);
  assert.equal(COACH_SYSTEM_HANT, JSON.parse(read("../../src/badminton/coach_texts.zh-Hant.json")).system);
  // App 里的那份也要一样
  assert.equal(COACH_SYSTEM_EN, JSON.parse(read("../../ios/AnalysisKit/Sources/AnalysisKit/Resources/coach_texts.en.json")).system);
  assert.equal(COACH_SYSTEM_HANT, JSON.parse(read("../../ios/AnalysisKit/Sources/AnalysisKit/Resources/coach_texts.zh-Hant.json")).system);
  assert.equal(coachSystem(coachLang("en")), COACH_SYSTEM_EN);
  assert.equal(coachSystem(coachLang("zh-Hant")), COACH_SYSTEM_HANT);
  assert.equal(coachSystem(coachLang(undefined)), COACH_SYSTEM);
  assert.equal(coachSystem(coachLang("fr")), COACH_SYSTEM);
});

test("按语言的用户消息、默认名字和去掉抄回来的名字行", () => {
  const p = { name: "Ann", draft: "x\n", times: [], values: [] };
  assert.equal(coachUser(p, "en"), "Player: Ann\n\nDraft report:\n\nx\n");
  assert.equal(coachUser(p, "zh-Hant"), "球員：Ann\n\n報告草稿：\n\nx\n");
  assert.equal(coachUser(p), "球员：Ann\n\n报告草稿：\n\nx\n");
  assert.equal(defaultName(2, "en"), "Player 2");
  assert.equal(coachPlayers([{ draft: "d", times: [], values: [] }], "zh-Hant")[0].name, "球員 1");
  for (const head of ["Player: Ann\n\n", "球員：Ann\n", "球员：Ann\n", "## Ann\n\n"]) assert.equal(stripEcho(head + "Good."), "Good.");
});

test("数字校验和 Python 的结论一样", () => {
  let n = 0;
  for (const c of golden.cases) {
    const coach = JSON.parse(c.coach);
    const players = coachPlayers(coach.reports);
    assert.ok(players, c.name);
    coach.reports.forEach((rep, i) => {
      const want = c.checks.find((x) => x.player_id === rep.player_id).bad;
      const texts = [rep.text, ...c.probes];
      texts.forEach((t, k) => assert.deepEqual(checkNumbers(t, players[i].times, players[i].values), want[k], `${c.name} ${rep.name} ${k}`));
      assert.equal(coachUser(players[i]), rep.prompt.user);
      n += texts.length;
    });
  }
  assert.ok(n > 100);
});

test("小数位数、全角数字、正好一半", () => {
  assert.deepEqual(checkNumbers("下压 33% 和 33.3%，６:12 看一下", ["6:12"], [33.33]), []);
  assert.deepEqual(checkNumbers("下压 34%，6:13", ["6:12"], [33.33]), ["6:13", "34"]);
  assert.deepEqual(checkNumbers("0.5 米写成 0 或 1", [], [0.5]), []); // Python 取偶数得 0，toFixed 得 1：两种都认
  assert.deepEqual(checkNumbers("12.5 写成 12、13", [], [12.5]), []);
  assert.deepEqual(checkNumbers("第 2 条", [], [1]), ["2"]);
});

test("交上来的草稿：格式不对不收，没有优点和改进点的不问模型", () => {
  assert.equal(coachPlayers(undefined), null);
  assert.equal(coachPlayers([]), null);
  assert.equal(coachPlayers([{ name: "甲", draft: "x" }]), null);
  assert.equal(coachPlayers([{ name: "甲", draft: "x".repeat(4001), times: [], values: [] }]), null);
  assert.equal(coachPlayers(Array.from({ length: 7 }, () => ({ name: "甲", draft: "x", times: [], values: [] }))), null);
  const [p, q] = coachPlayers([
    { name: " 甲\n乙 ", draft: "总结。\n\n**做得好的**　快 3 米", times: ["1:02", 5], values: [3, "4", NaN] },
    { name: "", draft: "这段录像没有足够可靠的发现。", times: [], values: [] },
  ]);
  assert.deepEqual([p.name, p.times, p.values, needsModel(p)], ["甲 乙", ["1:02"], [3], true]);
  assert.deepEqual([q.name, needsModel(q)], ["球员 2", false]);
  assert.equal(coachMarkdown([{ name: "甲", text: "好\n" }, { name: "乙", text: "行" }]), "## 甲\n\n好\n\n## 乙\n\n行");
});
