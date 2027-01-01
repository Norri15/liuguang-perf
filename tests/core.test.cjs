'use strict';
/* 流光 · 性能调度 —— WebUI core.js 离线单测（node tests/core.test.cjs） */
const assert = require('assert');
const fs = require('fs');
const path = require('path');
const C = require(path.join(__dirname, '..', 'module', 'webroot', 'core.js'));

let pass = 0;
function ok(name, fn) {
  try { fn(); pass++; } catch (err) { console.error('FAIL:', name, '\n ', err.message); process.exitCode = 1; }
}
function throws(name, fn) { ok(name, () => assert.throws(fn)); }

// ---------- command 构造与白名单 ----------
ok('status 命令', () => assert.strictEqual(C.command('status'), "sh '" + C.CONTROL + "' status"));
ok('history 默认 180', () => assert.strictEqual(C.command('history'), "sh '" + C.CONTROL + "' history 180"));
ok('history 上限 240', () => assert.strictEqual(C.command('history', [999]), "sh '" + C.CONTROL + "' history 240"));
ok('logs 80', () => assert.strictEqual(C.command('logs', [30]), "sh '" + C.CONTROL + "' logs 30"));
ok('mode fast', () => assert.strictEqual(C.command('mode', ['fast']), "sh '" + C.CONTROL + "' mode 'fast'"));
ok('screen_off balance', () => assert.strictEqual(C.command('screen_off', ['balance']), "sh '" + C.CONTROL + "' screen_off 'balance'"));
ok('auto on', () => assert.strictEqual(C.command('auto', ['on']), "sh '" + C.CONTROL + "' auto on"));
ok('engine off', () => assert.strictEqual(C.command('engine', ['off']), "sh '" + C.CONTROL + "' engine off"));
ok('set burst off', () => assert.strictEqual(C.command('set', ['burst', 'off']), "sh '" + C.CONTROL + "' set burst off"));
ok('set threads on', () => assert.strictEqual(C.command('set', ['threads', 'on']), "sh '" + C.CONTROL + "' set threads on"));
ok('set display_oc on', () => assert.strictEqual(C.command('set', ['display_oc', 'on']), "sh '" + C.CONTROL + "' set display_oc on"));
ok('threads strategy prime', () => assert.strictEqual(C.command('threads', ['strategy', 'prime']), "sh '" + C.CONTROL + "' threads strategy prime"));
ok('threads clear', () => assert.strictEqual(C.command('threads', ['clear']), "sh '" + C.CONTROL + "' threads clear"));
ok('display hz 144', () => assert.strictEqual(C.command('display', ['hz', '144']), "sh '" + C.CONTROL + "' display hz 144"));
ok('display hz auto', () => assert.strictEqual(C.command('display', ['hz', 'auto']), "sh '" + C.CONTROL + "' display hz auto"));
ok('display sf off', () => assert.strictEqual(C.command('display', ['sf', 'off']), "sh '" + C.CONTROL + "' display sf off"));
ok('display sf 2', () => assert.strictEqual(C.command('display', ['sf', '2']), "sh '" + C.CONTROL + "' display sf 2"));
ok('display restore', () => assert.strictEqual(C.command('display', ['restore']), "sh '" + C.CONTROL + "' display restore"));
ok('tempwall l1 80', () => assert.strictEqual(C.command('tempwall', ['l1', '80']), "sh '" + C.CONTROL + "' tempwall l1 80"));
ok('tempwall reset', () => assert.strictEqual(C.command('tempwall', ['reset']), "sh '" + C.CONTROL + "' tempwall reset"));
ok('set tempwall on', () => assert.strictEqual(C.command('set', ['tempwall', 'on']), "sh '" + C.CONTROL + "' set tempwall on"));
ok('set cfb_unlock off', () => assert.strictEqual(C.command('set', ['cfb_unlock', 'off']), "sh '" + C.CONTROL + "' set cfb_unlock off"));
ok('set mi_unlock off', () => assert.strictEqual(C.command('set', ['mi_unlock', 'off']), "sh '" + C.CONTROL + "' set mi_unlock off"));
ok('exportlog 导出日志', () => assert.strictEqual(C.command('exportlog'), "sh '" + C.CONTROL + "' exportlog"));
ok('redetect 重新识别策略', () => assert.strictEqual(C.command('redetect'), "sh '" + C.CONTROL + "' redetect"));
ok('rule 写入', () => assert.strictEqual(C.command('rule', ['com.example.app', 'balance']),
  "sh '" + C.CONTROL + "' rule 'com.example.app' 'balance'"));
ok('rule auto', () => assert.strictEqual(C.command('rule', ['com.example.app', 'auto']),
  "sh '" + C.CONTROL + "' rule 'com.example.app' 'auto'"));
ok('addgame 带名称', () => assert.strictEqual(C.command('addgame', ['com.example.g', '我的 游戏']),
  "sh '" + C.CONTROL + "' addgame 'com.example.g' '我的 游戏'"));
ok('addgame 清理换行', () => assert.strictEqual(C.command('addgame', ['com.example.g', 'a\nb\tc']),
  "sh '" + C.CONTROL + "' addgame 'com.example.g' 'a b c'"));
ok('quote 单引号转义', () => assert.strictEqual(C.quote("a'b"), "'a'\\''b'"));
throws('拒绝带单引号的包名', () => C.command('delgame', ["com.ex'ample.g"]));
ok('tune', () => assert.strictEqual(C.command('tune', ['load_hi', '80']), "sh '" + C.CONTROL + "' tune load_hi 80"));
ok('logline', () => assert.strictEqual(C.command('logline', ['warn', 'ui', 'hello\tworld']),
  "sh '" + C.CONTROL + "' logline 'warn' 'ui' 'hello world'"));

throws('拒绝未知指令', () => C.command('rm-rf', []));
throws('拒绝 status 带参', () => C.command('status', ['x']));
throws('拒绝非法模式', () => C.command('mode', ['turbo']));
throws('拒绝非法熄屏模式', () => C.command('screen_off', ['crazy']));
throws('拒绝非法 auto 参数', () => C.command('auto', ['maybe']));
throws('拒绝非法 set key', () => C.command('set', ['foo', 'on']));
throws('拒绝非法包名', () => C.command('rule', ['bad pkg', 'fast']));
throws('拒绝单段包名', () => C.command('rule', ['nodot', 'fast']));
throws('拒绝 .. 包名', () => C.command('rule', ['com..bad', 'fast']));
throws('拒绝非法规则模式', () => C.command('rule', ['com.a.b', 'delete']));
throws('拒绝超长游戏名', () => C.command('addgame', ['com.a.b', 'x'.repeat(49)]));
throws('拒绝非法 tune key', () => C.command('tune', ['foo', '1']));
throws('拒绝越界 tune 值', () => C.command('tune', ['load_hi', '1000']));
throws('拒绝非数字 tune', () => C.command('tune', ['load_hi', '8x']));
throws('拒绝非法日志级别', () => C.command('logline', ['debug', 'ui', 'x']));
throws('拒绝非法日志标签', () => C.command('logline', ['info', 'bad tag', 'x']));
throws('拒绝非法线程策略', () => C.command('threads', ['strategy', 'turbo']));
throws('拒绝非法线程命令', () => C.command('threads', ['bind', '1']));
throws('拒绝越界刷新率 400', () => C.command('display', ['hz', '400']));
throws('拒绝过低刷新率 23', () => C.command('display', ['hz', '23']));
throws('拒绝非数字刷新率', () => C.command('display', ['hz', '120x']));
throws('拒绝越界 SF 索引', () => C.command('display', ['sf', '32']));
throws('拒绝非法 display pin', () => C.command('display', ['pin', 'maybe']));
throws('拒绝非法 display 子命令', () => C.command('display', ['format']));
throws('拒绝越界温度墙 l1', () => C.command('tempwall', ['l1', '20']));
throws('拒绝越界温度墙 l4', () => C.command('tempwall', ['l4', '120']));
throws('拒绝非数字温度墙', () => C.command('tempwall', ['l2', '88c']));
throws('拒绝未知温度墙档位', () => C.command('tempwall', ['l5', '90']));
throws('拒绝 redetect 带参', () => C.command('redetect', ['x']));
ok('FLAGS 含线程、屏幕与温度墙开关', () => {
  ['threads', 'display_oc', 'display_pin', 'tempwall', 'cfb_unlock', 'mi_unlock'].forEach((k) => assert.ok(C.FLAGS.indexOf(k) !== -1));
});

// ---------- 解析器 ----------
const snap = C.parseSnapshot([
  's|mode=performance|want=fast|fg=com.tencent.tmgp.sgame|screen=awake|load=46|temp=43|batt=76|charging=0|level=1|btemp=35|daemon=running',
  'c|policy0|1681610|300000|1681610|2270000|2',
  'c|policy7|2444631|500000|2444631|3300000|1',
  'c|policyX|1|1|1|1|1',
  'c|policy0|1|1|1|1|1'
].join('\n'));
ok('snapshot 状态字段', () => {
  assert.strictEqual(snap.state.mode, 'performance');
  assert.strictEqual(snap.state.want, 'fast');
  assert.strictEqual(snap.state.fg, 'com.tencent.tmgp.sgame');
  assert.strictEqual(snap.state.load, 46);
  assert.strictEqual(snap.state.level, 1);
  assert.strictEqual(snap.state.daemon, 'running');
});
ok('snapshot 簇去重与校验', () => {
  assert.strictEqual(snap.clusters.length, 2);
  assert.strictEqual(snap.clusters[0].id, 'policy0');
  assert.strictEqual(snap.clusters[1].hwmax, 3300000);
});
ok('snapshot 脏数据回落', () => {
  const s2 = C.parseSnapshot('s|mode=weird|load=999|charging=2|screen=x');
  assert.strictEqual(s2.state.mode, 'performance');
  assert.strictEqual(s2.state.load, 100);
  assert.strictEqual(s2.state.charging, 0);
  assert.strictEqual(s2.state.screen, 'awake');
});

const hist = C.parseHistory('h\t1700000000\t55\t47\t80\tfast\t2\nh\tbad\tx\th\ti\tj\tk\nh\t1700000003\t20\t44\t80\tperformance\t0');
ok('history 解析与脏行过滤', () => {
  assert.strictEqual(hist.length, 2);
  assert.strictEqual(hist[0].mode, 'fast');
  assert.strictEqual(hist[1].temp, 44);
});

const rules = C.parseRules('r\tcom.example.reader\tbalance\t阅读器\nr\tbad pkg\tfast\tx\nr\tcom.a.b\tturbo\t名');
ok('rules 解析', () => {
  assert.strictEqual(rules.length, 1);
  assert.strictEqual(rules[0].label, '阅读器');
  assert.strictEqual(rules[0].mode, 'balance');
});

const games = C.parseGames('g\tcom.tencent.tmgp.sgame\t王者荣耀\tbuiltin\ng\tcom.example.new\t新游戏\tcustom\ng\tbad\tx\tbuiltin');
ok('games 解析', () => {
  assert.strictEqual(games.length, 2);
  assert.strictEqual(games[1].custom, true);
  assert.strictEqual(games[0].name, '王者荣耀');
});

const inst = C.parseInstalled('i\tcom.example.reader\t\ni\tcom.tencent.tmgp.sgame\t王者荣耀\ni\tnotapkg\tx');
ok('installed 解析', () => {
  assert.strictEqual(inst.length, 2);
  assert.strictEqual(inst[1].label, '王者荣耀');
});

const caps = C.parseCaps('cap\tbalance\t0\t792\t2270\ncap\tcrazy\t3\t0\t3300\ncap\tbogus\t0\t1\t1\ngen\tperformance\t90');
ok('caps 解析', () => {
  assert.strictEqual(caps.rows.length, 2);
  assert.strictEqual(caps.rows[0].mhz, 792);
  assert.strictEqual(caps.gen.performance, 90);
});

const tun = C.parseTunables('t\tload_hi\t80\nt\tload_mid\t40\nt\tunknown\t1\nt\tbatt_low\tabc');
ok('tunables 解析', () => {
  assert.deepStrictEqual(tun, { load_hi: 80, load_mid: 40 });
});

const diag = C.parseDiag('d\tok\tSoC 功耗模型\tsdm8g3（topology）\nd\tweird\t项\t详情\nd\tfail\t节点\t缺失');
ok('diag 解析', () => {
  assert.strictEqual(diag.length, 3);
  assert.strictEqual(diag[1].level, 'warn');
  assert.strictEqual(diag[2].detail, '缺失');
});

const logs = C.parseLogs('l\t2027-01-01 00:00:00\tinfo\tengine\t模式切换 performance -> fast\nl\tx\tmystery\ttag\tmsg');
ok('logs 解析', () => {
  assert.strictEqual(logs.length, 2);
  assert.strictEqual(logs[0].tag, 'engine');
  assert.strictEqual(logs[1].level, 'info');
});

const dev = C.parseDevice('kv\tdevice\t机型\tTestPhone\nkv\tmodule\t版本\tv1.0.0\nbad line');
ok('device 解析', () => {
  assert.strictEqual(dev.length, 2);
  assert.strictEqual(dev[1].value, 'v1.0.0');
});

ok('温度归一化', () => {
  assert.strictEqual(C.normTemp(45000), 45);
  assert.strictEqual(C.normTemp(4500), 45);
  assert.strictEqual(C.normTemp(450), 45);
  assert.strictEqual(C.normTemp(45), 45);
  assert.strictEqual(C.normTemp('x'), 0);
});
ok('频率格式化', () => {
  assert.strictEqual(C.khzText(2841600), '2.84 GHz');
  assert.strictEqual(C.khzText(792000), '792 MHz');
  assert.strictEqual(C.mhzText(0), 'MAX');
  assert.strictEqual(C.mhzText(2270), '2.27 GHz');
});
ok('温控百分比表', () => {
  assert.strictEqual(C.thermalPct('performance', 4), 55);
  assert.strictEqual(C.thermalPct('crazy', 2), 88);
  assert.strictEqual(C.thermalPct('balance', 1), 85);
  assert.strictEqual(C.thermalPct('powersave', 0), 100);
});

// 静态一致性：core.js 用到的子命令在 control.sh 里都有分发分支
ok('control.sh 含全部所需子命令', () => {
  const sh = fs.readFileSync(path.join(__dirname, '..', 'module', 'script', 'control.sh'), 'utf8');
  ['status', 'snapshot', 'history', 'mode', 'screen_off', 'auto', 'set', 'engine', 'rule', 'rules',
    'games', 'installed', 'addgame', 'delgame', 'caps', 'tunables', 'tune', 'tempwall', 'threads', 'display', 'diag', 'logs',
    'logline', 'clearlog', 'backup', 'import', 'device', 'redetect'].forEach(function (sub) {
    assert.ok(new RegExp('\\b' + sub + '\\)').test(sh), '缺少分发: ' + sub);
  });
});

// ---------- exec 桥接模拟 ----------
(async function () {
  try {
    const host = {};
    host.ksu = { exec(cmd, opt, cb) { assert.strictEqual(cmd, "sh '" + C.CONTROL + "' status"); host[cb](0, 'version\tv1.0.0\n', ''); } };
    const r = await C.exec(host, C.command('status'));
    assert.ok(r.stdout.indexOf('v1.0.0') !== -1);
    pass++;

    const host2 = {};
    host2.ksu = { exec(cmd, opt, cb) { host2[cb](1, '', 'control: 无效模式'); } };
    await assert.rejects(C.exec(host2, C.command('mode', ['fast'])), /无效模式/);
    pass++;

    await assert.rejects(C.exec({}, 'x'), /桥接/);
    pass++;
  } catch (err) {
    console.error('FAIL: exec 桥接用例\n ', err.message);
    process.exitCode = 1;
  }
  if (!process.exitCode) console.log('core.test.cjs：通过 ' + pass + ' 项');
})();

