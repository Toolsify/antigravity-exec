# agye 接口规格（第 2 步，仅文档）

`agye` 是 Claude Code 插件：把 Antigravity CLI（`agy`）当作 `cxe` 之外的第二个工程师，用同样的流程驱动
（Claude 写 brief → 后台运行 → 读产物 → 验收）。主控始终是 Claude Code，`agy` 只干活。

本文件是交给 Codex 实现的唯一依据。标记说明：

- **[已验证]**：已用 `agy` 1.5.25 在未登录状态下实测，或来自 cxe 源码。
- **[待定]**：必须登录后才能确认，第 6 步实测后回填。实现时集中放在一张表或常量里，便于改，不要散落。
- 登录前严禁运行 `agy -p`（会触发登录等待）。测试一律用假的 `agy`。

## 1. 命名与目录

| 项 | 取值 |
|---|---|
| 插件名 / 命令行 | `agye`（对应 cxe 的 `cxe`） |
| 仓库位置 | `~/workspace/agye/`（本地 git 仓库，不 push） |
| 配置 | `~/.config/agye/defaults.env`，环境变量前缀 `AGYE_` |
| 运行产物根目录 | `~/.cache/agye/runs/<时间戳>-<pid>/` |
| 实现语言 | `/usr/bin/perl` + 核心模块（含 `JSON::PP`），与 cxe 一致，不引第三方依赖 |

```
agye/
  .claude-plugin/plugin.json        # name=agye，不写 version，无个人姓名邮箱
  .claude-plugin/marketplace.json   # name=agye-local，plugins[{name:agye, source:"./"}]
  bin/agye                          # 主程序（Perl）
  commands/agye.md                  # /agye:agye 手动命令
  skills/task-run/SKILL.md          # /agye:task-run（cxe:task-run 的 agy 变体）
  install.sh                        # 链接到 ~/.local/bin/agye，规则同 cxe 的 install.sh
  defaults.env.example
  docs/spec.md                      # 本文件
  tests/                            # fake-agy、run.sh、suite.sh、signal 测试、plugin.pl
  LICENSE  README.md
```

**验收复用 `cxe:task-accept`，本插件不带 task-accept。** 原因：它只读产物目录，不关心引擎；封装合成
Codex 风格的 `turn.completed` 事件即可（见 §5）。它的修复环节写死了调 `cxe`，所以 agy 的 `NEEDS_FIX`
由 Codex 修，这是预期行为。

派生说明：guardian（进程组守护）思路取自 cxe（MIT，Copyright (c) 2026 Toolsify）。凡逐段移植的代码，
文件头保留原版权与 MIT 声明；仓库根放 LICENSE（MIT，版权行同时列出原作者）。

## 2. 命令行

```
agye [options] [--task-file FILE | task words...] [-- native args...]
  -m, --model MODEL       传给 agy --model
  -e, --effort EFFORT     传给 agy --effort（low|medium|high|xhigh|max，由 agy 自己校验）
      --sandbox MODE      ws | ro        （默认 ro；没有 yolo）
  -C, --cd DIR            在 DIR 中运行 agy（agy 没有 -C，由封装 chdir）
      --task-file FILE    从文件读提示词（否则取参数词，或 stdin）
      --out-dir DIR       产物目录
      --timeout DUR       agy 的 --print-timeout，Go duration 写法，默认 45m
      --dry-run           只打印 agy 的完整 argv（每行一个参数），不建产物、不启动
  -h, --help
```

行为与 cxe 对齐的部分 **[已验证，来自 cxe 源码]**：

- 提示词来源三选一：参数词（空格拼接）、`--task-file`、stdin；同时给文件和参数词 → 用法错误。仅含空格、tab、CR、LF
  的提示词算空，退出 64。
- 选项解析到第一个非选项词为止，其后原样视为任务文本；`--` 之后全部是 native 参数，原样透传给 `agy`。
- 未知选项、缺值、空路径、`-C` 指向非目录：退出 64，信息带 `agye:` 前缀。
- 默认值优先级：命令行 > 环境变量 `AGYE_*` > defaults.env；未知键只警告。解析 defaults.env 时不做 shell 展开。
- `--out-dir` 规则同 cxe：必须是真目录（不能是符号链接）；已存在保留文件名则拒绝；非空且权限不是 0700 则拒绝；
  空目录自动 chmod 0700；所有文件 `O_EXCL` 创建，umask 0077。

**与 cxe 的差异：**

1. 沙箱只有 `ws`/`ro`，默认 `ro`（cxe 默认取决于 Codex 配置，agye 无此兜底，所以取最保守值）。不提供 yolo。
2. 提示词走参数而不是 stdin：`agy -p` 必须带值，实测 `-p` 会把后面的 `--output-format` 当成提示词，退出 2
   **[已验证]**。用 `-p=<提示词>` 的附着写法，避免提示词以 `-` 开头被误判（agy 自己的报错也推荐这个写法）。
   - 提示词含 NUL 字节 → 退出 64；超过 128 KiB → 退出 64（macOS `ARG_MAX` 为 1 MiB，且提示词会出现在
     `ps` 里，所以 brief 不得含密钥，这与全局预检规则一致）。
   - `cmd.txt` 和 `--dry-run` 里用占位符 `-p=<task.md>` 代替提示词本身。
3. native 参数护栏（按规范化名字判定，不做字面匹配）。agy 是 Go flag 风格，同一选项可写成 `-name`、`--name`、
   `-name=value`、`--name=value`，同名选项后者覆盖前者，所以封装拼出的档位参数必须不可被 `--` 之后的内容覆盖。
   对 `--` 之后的**每个**以 `-` 开头的元素，取第一个 `=` 之前的部分作为名字，依次判定，命中即退出 64：
   - 以 `--` 开头：去掉前导 `--`、转小写；等于托管名，或等于 `no-` 加托管名 → 拒绝。托管名集合：
     `print`、`prompt`、`prompt-interactive`、`output-format`、`input-format`、`print-timeout`、`sandbox`、`mode`、
     `settings`、`dangerously-skip-permissions`、`continue`、`conversation`、`resume`。
   - 以单个 `-` 开头且名字恰好是「`-` 加一个字符」：字符为 `p`/`i`/`c`/`r`（`--print`/`--prompt-interactive`/
     `--continue`/`--conversation` 的短别名）→ 拒绝；其他单字符原样放行（由 agy 自己报未定义）。
   - 以单个 `-` 开头且名字多于一个字符（Go 风格单横线长名 `-sandbox=false`、短选项合并 `-xp`、粘连值 `-pfoo`）
     → 一律拒绝，信息提示改用 `--long`、`-x value` 或 `-x=value`。单独的 `-` 视为位置参数，放行。
   拒绝信息要带上选项名并说明该选项由 agye 管理或写法不被接受。其余（如 `--add-dir`、`--agent`、`--log-file`）
   原样透传，放在封装自己的参数之后。这条是黑名单，U10 之后评估是否改成白名单。
4. 模型护栏：`--model`/`AGYE_MODEL` 匹配 `/claude|sonnet|opus|fable/i` 时退出 64，除非设置 `AGYE_ALLOW_CLAUDE=1`。
   这是落实已定决策「agy 里默认用 Gemini，不用 Claude 模型」。`--model`、`--effort`（含环境变量与 defaults.env
   来源）的值不得以 `-` 开头，否则退出 64，避免它被拼进 agy 参数后吞掉或变成另一个选项。
5. 新增 `--timeout`，默认 45m（cxe 没有；`agy -p` 默认 `0s` 即无限等待，后台任务不能无限挂着）。
   值必须是严格大于 0 的 Go duration（含 `AGYE_TIMEOUT` 与 defaults.env 来源）；`0`、`0s`、`0.0s`、负值 → 退出 64。

## 3. 执行流程（顺序固定）

1. 解析参数与默认值，校验（失败 64，此时尚未建产物）。
2. `--dry-run`：打印 argv，退出 0。
3. 屏蔽取消信号，建产物目录并创建 §5 的文件，打印 `agye: out-dir: <dir>` 到 stderr。
4. 写 `cmd.txt`，保存 `task.md`（读 stdin 时仍要响应取消信号，实现同 cxe 的轮询读法）。
5. **登录预检**（§7）。失败 → 记 `turn.failed`，退出 69，不启动 `agy -p`。
6. 启动 guardian 与 agy 子进程（§6），子进程 stdin 重定向到 `/dev/null`，stdout 写入 `result.json`，
   stderr 写入 `stderr.log`。
7. 等待结束；按 §8 判定；写 `last.txt`、`events.jsonl` 末行、`exit.code`。
8. stderr 打印 `agye: exit <code>; last: <dir>/last.txt`；失败时附 stderr 尾部（最多 10 行、2048 字节，
   控制字符替换为 `?`，规则同 cxe）。stdout 是 TTY 时回显 `last.txt`。

## 4. 拼出的 agy 参数

```
agy -p=<提示词> --output-format json --print-timeout <DUR>
    [--model M] [--effort E]
    <沙箱档位参数> --settings '<JSON>'
    <native 参数...>
```

沙箱档位 **[待定，第 6 步实测后定稿]**，暂定值如下，代码里放在一张表：

| 档位 | 暂定参数 | 意图 |
|---|---|---|
| `ro` | `--sandbox --mode plan` | 只读调查、审查；不应改任何文件 |
| `ws` | `--sandbox --mode auto` | 工作区内改代码、跑测试、本地提交 |

依据与风险：无头模式下未批准的操作会被「软拒绝」，运行继续且退出码 0（官方文档）。若 `ws` 用
`accept-edits`，跑测试的命令会被悄悄拒掉而任务看似成功，所以暂定 `auto` + OS 沙箱兜底；是否成立由第 6 步实测。

`--settings` 注入会话级权限（**[待定]** 规则语法与通配符是否生效），不碰用户的全局 settings。暂定 deny 清单
（deny 在所有模式下都生效）：`command(git push*)`、`command(ssh*)`、`command(scp*)`、`command(sudo*)`。
不禁 `git commit`，因为 Codex 的工作流里也由工程师本地提交；push 只由用户放行。`ro` 档另加写文件类 deny。

固定带 `--output-format json`：只有单个 JSON 信封（`conversation_id, status, response, error,
duration_seconds, num_turns, usage{...}, finished_reason`）**[已验证字段，来自两次未登录的失败信封]**。

## 5. 产物与事件（与 cxe 兼容，外加一个）

| 文件 | 内容 |
|---|---|
| `task.md` | 提示词原文 |
| `cmd.txt` | 最终 argv，每行一个，提示词用占位符 |
| `result.json` | **agye 独有**：agy stdout 原样（信封） |
| `events.jsonl` | 合成事件，见下 |
| `last.txt` | 成功：信封里 `response`；失败：有 `response` 就写，没有则为空 |
| `stderr.log` | agy 的 stderr；预检失败时包含预检输出 |
| `exit.code` | 数字加换行；**无论怎么结束都必须写完整**（含被信号取消） |

`events.jsonl`（逐行 JSON）：

```
{"type":"run.started","engine":"agy","run":"<out-dir 的目录名>","cwd":"…","model":"…|null","sandbox":"ws|ro"}
{"type":"turn.completed","engine":"agy","run":"…","conversation_id":"…","status":"…","finished_reason":"…","duration_seconds":0,"num_turns":0,"usage":{…}}
{"type":"turn.failed","engine":"agy","run":"…","reason":"precheck|status|exit|parse|timeout|signal","status":"…","error":"…"}
```

- `turn.completed` 只在 §8 判定成功时写，且只写一次；失败写 `turn.failed`；被 SIGKILL 杀死则两者都没有——
  这正是 `cxe:task-accept` 要求的「找不到本次的 `turn.completed` → BLOCKED」。
- `run` 字段用于证明该事件属于本次运行。
- 事件里不放提示词原文，不放环境变量，不放 `result.json` 以外的敏感信息。

## 6. 进程控制（与 cxe 的 guardian 行为一致 **[已验证，来自 cxe 源码]**）

- 单独的 guardian 进程建立自己的进程组；agy 及其所有子孙进程加入该组；wrapper 退出前保证整组被清理。
- 收到 HUP/INT/QUIT/TERM：转发给整个进程组；2 秒宽限后 KILL。`exit.code` 记 `128+信号号`（129/130/131/143），
  KILL 升级记 137。继承来的 `nohup` 式 HUP 忽略要保留；TERM 永远视为取消。
- 取消信号在整个收尾阶段保持屏蔽，保证 `exit.code` 不会写一半。
- guardian 与 wrapper 之间用管道握手；wrapper 在 guardian 就绪前不启动 agy。
- 额外的**看门狗**：墙钟超过 `--timeout` + 60 秒仍未结束 → 按取消流程 TERM→2s→KILL，退出 124。
  原因：`--print-timeout` 管不到登录阶段 **[已验证：加了 `--print-timeout 5s` 仍然挂起]**。
- 有未结束的写入时同一仓库不得并行，这条由 skill 层负责，不在 `agye` 内部实现。

## 7. 登录预检

- 命令：`agy models`（**[已验证]** 未登录时约 2 秒内输出 `Error: Please sign in…` 并退出 1；
  登录后的成功输出与退出码 **[待定]**）。
- 预检自带 15 秒看门狗，超时按进程组清理；预检输出写入 `stderr.log`，不进 `last.txt`。
- 通过条件：退出 0。其余（退出非 0、超时、`agy` 不存在）一律失败：退出 69（`agy` 不存在退出 127），
  stderr 给出一行指引：`agye: not signed in to agy; run 'agy' interactively to sign in`。
- 预检是**强制**步骤，没有关闭开关；这是因为未登录的 `agy -p` 会挂起而不是报错退出。
- 预检失败时 skill 层的处理：暂停并如实报告，**不**自动改派 Codex、不重试。

## 8. 结果判定（失败即关闭 / fail-closed）

只在以下全部满足时判成功（退出 0）：

1. 没有被信号取消，看门狗没触发，agy 退出码为 0；
2. `result.json` 是合法 JSON 对象；
3. `status`（忽略大小写）属于成功集合 **[待定]**，暂定 `success|ok|completed|done`，可用 `AGYE_OK_STATUS`
   （逗号分隔）覆盖；实测后固定为真实值；
4. `error` 为空或缺失；
5. `response` 去掉空白后非空。

退出码映射（优先级自上而下，取第一个命中）：

| 退出码 | 含义 |
|---|---|
| 128+N | 被信号 N 取消（HUP/INT/QUIT/TERM 为 129/130/131/143；KILL 升级为 137） |
| 124 | 看门狗超时 |
| 127 | 找不到 `agy` |
| 69 | 登录预检失败 |
| 64 | 用法错误（沿用 cxe） |
| 74 | 封装自身的 I/O、guardian 故障（沿用 cxe） |
| 1–63 | agy 自己的非 0 退出码，原样透传（实测 2 = 参数用法错误）；超出此范围按 70 处理，真实值写进事件 |
| 70 | agy 退出 0，但 §8 判定不成功（status 不对、有 error、响应为空、JSON 不合法） |
| 0 | 成功 |

## 9. 配置文件

`defaults.env.example`（全部注释掉，供用户取消注释）：

```
# AGYE_MODEL=<登录后用 agy models 查到的 Gemini 模型 id>
# AGYE_EFFORT=
# AGYE_SANDBOX=ws
# AGYE_OUT_ROOT=/absolute/path/to/runs
# AGYE_TIMEOUT=45m
# AGYE_OK_STATUS=success,ok,completed,done
```

`AGYE_MODEL` 默认不填：模型 id 要登录后才能查到 **[待定]**。

## 10. 插件层（skill 与命令）

`/agye:task-run` 以 `cxe:task-run` 为蓝本，差异仅限：

- 引擎与选项：调用 `agye`，只转发用户明确给出的 `-m/-e/--sandbox/--timeout`；代码改动 `--sandbox ws`，
  只读调研/审查 `--sandbox ro`；不提供 yolo。
- 启动检查读 `agye: out-dir: `；完成检查四项不变，且 `turn.completed` 事件必须带 `engine:"agy"` 与本次 `run`。
- 预检失败（69）、额度耗尽、登录失败：暂停并报告，不切换模型或账号。
- brief 模板追加两条固定规则：(a) agy 只读 `GEMINI.md`/`AGENTS.md`，不读 `CLAUDE.md`、记忆，相关规则必须写进 brief
  （沿用全局「写 brief 前预检」）；(b) agy 的 OS 沙箱会挡 `~/.ssh`、`.env`、`~/.git-credentials` 且默认无网络，
  brief 只写凭证引用，不得指望它去读密钥。
- 完成后调用 `cxe:task-accept`（跨插件复用）；在 skill 文本里写明：`NEEDS_FIX` 的修复由 Codex 经 `cxe` 做。
- 活跃运行台账与 cxe 共用，合计最多 4 个；同一仓库有未结束的写入时不得再启动（cxe 或 agye 均算）。
- 不得自动 `push`，不得安装/更新插件；这些仍需用户逐次放行。

`/agye:agye` 命令：对应 `/cxe:cxe`，单次后台运行后由 Claude 审 diff；不改代码、不提交。

## 11. 测试要求（第 3 步验收依据）

测试全程使用假的 `agy`，**不得调用真 `agy`，不得读写真实的 `~/.gemini`、`~/.claude`、`~/.config`**。沿用 cxe 的做法：
`HOME` 指向临时目录；PATH 只含假 `agy` 与系统工具；macOS 下用 `sandbox-exec` 禁止写临时目录之外；
运行前后对真实 HOME 做 lstat 快照比对。

假 `agy`（`tests/fake-agy`）至少支持这些模式（环境变量切换）：

| 模式 | 行为 |
|---|---|
| 默认 | 打印成功信封，退出 0；记录 argv（NUL 分隔）、cwd、stdin 到 `$HOME/fake/` |
| `models` 子命令 | 默认退出 0；`FAKE_MODELS=unauth` 退出 1 并输出登录提示；`FAKE_MODELS=hang` 一直挂起 |
| 失败信封 | `status:"ERROR"` 或带 `error`、空 `response`、非法 JSON、空输出，均退出 0 |
| 非 0 退出 | 1、2、70、139 |
| 挂起/信号 | 与 cxe 的 `fake-codex` 对应：`grandchild`、`stubborn`、`exit-cleanly`、`count-term`、`release` |

必须覆盖的行为（与 cxe 的 `suite.sh` 一一对应，除去 Codex 专属的原生参数分类逻辑）：

- 用法错误全部退出 64 且不启动 agy：空提示词、缺值、未知选项、native 护栏（含单横线长名、短选项合并、`--no-` 前缀、大小写变体）、非正 `--timeout`、以 `-` 开头的 model/effort 值、提示词含 NUL 或超 128 KiB、
  `-C` 非目录、文件与参数词同时给出、Claude 模型护栏。
- argv 构造：提示词字节原样（含换行、`-` 开头、非 UTF-8）；`cmd.txt` 与假 agy 记录的 argv 一致（占位符除外）；
  native 参数顺序与边界保持；`--dry-run` 不建产物。
- 产物：7 个文件齐全且权限 0600、目录 0700；已有产物名/符号链接/非空开放权限目录被拒；`exit.code` 完整。
- 预检：未登录/挂起/agy 缺失 → 69/69/127 且**未**执行 `agy -p`（假 agy 的调用记录里没有 `-p=`）。
- 判定：每种失败信封 → 70 且写 `turn.failed`；成功信封 → 0 且写 `turn.completed` 且 `last.txt` 非空；
  `AGYE_OK_STATUS` 覆盖有效；agy 的 1/2 透传，139 变 70。
- 信号：HUP/INT/QUIT/TERM → 129/130/131/143（预检阶段同样）；顽固子进程与孙进程 2 秒后被一起杀掉记 137（预检阶段同样）；连续 TERM；
  100 次重复 TERM 下 `exit.code` 始终完整；取消 stdin 读取阶段；看门狗超时 124。
- 默认值优先级（CLI > 环境 > 文件）、`AGYE_*` 未知键警告。
- `tests/plugin.pl`：校验 `.claude-plugin` 下仅有 `plugin.json` 与 `marketplace.json`，名称合法，无 `version`，
  无个人姓名/邮箱/本机路径。

## 12. 第 6 步（登录后）必须实测的清单

| 编号 | 要确认的事 | 影响 |
|---|---|---|
| U1 | 成功信封的 `status` 真实取值；各种失败的 `status`/`finished_reason` | §8 成功集合 |
| U2 | `--sandbox` + `--mode ro/ws` 无头真实表现：能否跑测试、`git add/commit`；能否写工作区外；有无网络 | §4 档位表 |
| U3 | `--settings` deny 规则语法与通配符是否生效；deny 是否真的拦住 `git push` | §4 deny 清单 |
| U4 | agy 被 TERM/KILL 后产物与会话状态是否完整、是否遗留子进程 | §6 |
| U5 | `-p=` 在多行、`-` 开头、较大提示词下是否正常；是否支持 stdin | §2 |
| U6 | `agy models` 登录后的退出码与输出；Gemini 4 的精确模型 id | §7、§9 |
| U7 | `--print-timeout` 到点时的退出码与信封内容 | §8 |
| U8 | `GEMINI.md`/`AGENTS.md` 在无头模式是否加载 | brief 模板 |
| U9 | `--output-format stream-json` 的事件形状，能否做实时进度 | 后续增强：目前 `json` 模式要到结束才有输出 |
| U10 | agy 的完整参数语法：是否接受单横线长名、`--no-*`、短选项合并、别名；重复选项是否后者覆盖；有无能覆盖 sandbox/mode 的环境变量或项目级 settings | §2.3 护栏；据此评估改成白名单 |
| U11 | 放行的 native 选项边界：`--add-dir` 是否扩大 `ws` 的可写范围，`--agent` 是否自带权限配置，`--log-file` 能否写任意路径 | §2.3 放行清单 |
| U12 | agy 自己被外部信号杀死（崩溃、OOM）时的退出表现；当前实现记 `128+N`，与「封装被取消」的退出码无法区分 | §8 退出码表、§5 reason 枚举 |

## 13. 非目标与已知局限

- 不做并行多实例调度、不做 worktree 管理（由 skill/用户层面负责）。
- 不自动切换模型或账号；额度耗尽/登录失败只暂停报告。
- `result.json` 在运行结束前为空，后台运行期间看不到实时进度（待 U9 评估）。
- 提示词在 `ps` 里可见（`agy -p` 的限制）；靠「brief 不含密钥」规则兜底，没有程序强制。
- 终审留下的非阻断待办（Step 6 之前不处理，不影响失败即关闭）：agy 被外部信号杀死与封装被取消共用 `128+N`（U12）；
  升级 KILL 只发给进程组，若 agy 自行脱离进程组则等待可能不返回（未验证）；产物建好后的提示词错误记成
  `reason:"status"`，§5 的 reason 枚举没有对应值；`eval` 块依赖末尾裸哈希作返回值，写法脆弱。
- 失败信封的 `status` 取值未穷举，成功集合在 U1 之前是推测值；采用 fail-closed，宁可误报失败也不误报成功。
