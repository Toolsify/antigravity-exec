# agye 接口规格

[English](spec.md)

`agye` 是 Claude Code 插件：把 Antigravity CLI（`agy`）当作 `cxe` 之外的第二个工程师，用同样的流程驱动
（Claude 写 brief → 后台运行 → 读产物 → 验收）。主控始终是 Claude Code，`agy` 只干活。

本文件是交给 Codex 实现的唯一依据。标记说明：

- **[已验证]**：已用 `agy` 1.5.25 在未登录状态下实测，或来自 cxe 源码。
- **已实测 2026-12-08**：依据已登录的 `agy` 1.5.25 免费账号真机实测记录，覆盖范围见 §12。
- **[待定]**：需要登录后进一步确认，实现集中放在表或常量里。
- 登录前严禁运行 `agy -p`（会触发登录等待）。测试一律用假的 `agy`。

## 1. 命名与目录

| 项 | 取值 |
|---|---|
| 插件名 / 命令行 | `agye`（对应 cxe 的 `cxe`） |
| 仓库位置 | [Toolsify/antigravity-exec](https://github.com/Toolsify/antigravity-exec) |
| 配置 | `~/.config/agye/defaults.env`，环境变量前缀 `AGYE_` |
| 运行产物根目录 | `~/.cache/agye/runs/<时间戳>-<pid>/` |
| 实现语言 | `/usr/bin/perl` + 核心模块（含 `JSON::PP`），与 cxe 一致，不引第三方依赖 |

```
agye/
  .claude-plugin/plugin.json        # name=agye，不写 version，无个人姓名邮箱
  .claude-plugin/marketplace.json   # name=antigravity-exec，plugins[{name:agye, source:"./"}]
  bin/agye                          # 主程序（Perl）
  commands/agye.md                  # /agye:agye 手动命令
  skills/task-run/SKILL.md          # /agye:task-run（cxe:task-run 的 agy 变体）
  install.sh                        # 链接到 ~/.local/bin/agye，规则同 cxe 的 install.sh
  defaults.env.example
  docs/spec.md                      # 接口规格（英文，默认）
  docs/spec.zh-CN.md                # 接口规格（简体中文）
  tests/                            # fake-agy、run.sh、suite.sh、signal 测试、plugin.pl
  LICENSE
  README.md
  README.zh-CN.md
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
      --allow-cmd PREFIX  追加命令前缀到 allow 白名单，可重复指定，仅支持命令行，需 --sandbox ws
  -C, --cd DIR            在 DIR 中运行 agy（agy 没有 -C，由封装 chdir）
      --task-file FILE    从文件读提示词（否则取参数词，或 stdin）
      --out-dir DIR       产物目录
      --timeout DUR       agy 的 --print-timeout，Go duration 写法，默认 45m
      --dry-run           打印 agy 的 argv（每行一个参数，包含最终 settings），不建产物、不启动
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
     `settings`、`dangerously-skip-permissions`、`continue`、`conversation`、`resume`、`allow-cmd`。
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

| 档位 | 参数 | 用途与写入权限 |
|---|---|---|
| `ro` | `--sandbox --mode plan` | 调查和审查。以 `plan` 模式和 allow 白名单执行只读策略，运行后检测工作区变化。 |
| `ws` | `--sandbox --mode accept-edits` | 修改工作区代码并运行已授权的测试。允许 `write_file(<工作区真实路径>)`。 |

`--settings` 以 `{"permissions":{"allow":[...],"deny":[...]}}` 注入会话级权限。JSON 使用 canonical 编码，`cmd.txt` 和
`--dry-run` 都显示最终的 settings。

- 两个档位的 allow 都从内置只读命令开始，顺序为 `ls`、`cat`、`head`、`tail`、`wc`、`grep`、`pwd`、
  `git status`、`git diff`、`git log`、`git show`。每项采用 `command(<命令前缀>)` 语法，前缀可包含子命令。
- allow 规则只匹配命令前缀，参数仍由命令处理。OS 沙箱允许写入工作区，因此在 `ro` 下，`git diff`、`git log`、
  `git show` 仍能通过 `--output=<文件>` 写入工作区。运行后将 `git status --short`（非 Git 工作区使用文件清单）
  与启动前的基线比较，并将差异报告为可能违反 `ro`。基线比较属于检测性控制，无法硬性保证工作区不被写入。
- `--allow-cmd PREFIX` 需要 `--sandbox ws`，有效档位为 `ro`（含默认值）时退出 64。OS 沙箱允许写入工作区，额外的
  命令授权会削弱 `ro` 的只读约束。重复指定可逐项追加 `command(PREFIX)`，也可写成 `--allow-cmd=PREFIX`。前缀须为
  有效 UTF-8，去掉首尾空白后，重复值保留首次出现的顺序，已内置的前缀保持在原位。空值、含 `*`、`(`、`)`、换行或
  其他控制字符的值、以 `-` 开头的值均退出 64。
  按空白分词后，取首词的 basename 并忽略大小写，若为 `sh`、`bash`、`zsh`、`dash`、`ksh`、`fish`、`env`、`eval`、
  `exec`、`xargs`、`nohup`、`sudo`、`ssh`、`scp`、`csh`、`tcsh`、`ash`、`mksh`、`yash`、`rc`、`command`、
  `builtin`、`timeout`、`stdbuf`、`nice`、`time`、`doas`、`su`、`busybox` 或 `setsid`，则退出 64。
  开头两个词为 `git push` 时也退出 64，对应的 deny 规则优先。
  该选项只在封装层的命令行生效，使用时放在提示词和 native 分隔符 `--` 之前。
  首词阻止列表并不穷尽所有风险。`find`、`awk`、`sed`、`make`、`npm`、`npx`、`python3 -c` 和 `rg --pre`
  等前缀仍能执行任意命令。在 `ws` 下添加任何 `--allow-cmd` 都应视为允许在 OS 沙箱内任意执行，必须由用户审慎选择。
  例如，需要 ripgrep 时，可在 `ws` 下显式传入 `--allow-cmd rg`。
- `ws` 的 allow 最后一项是 `write_file(<工作区真实路径>)`，覆盖该目录下的文件。路径是 `-C` 目录（缺省为当前目录）
  经过 `abs_path` 解析后的结果。无法解析、路径为 `/`、含 `(`、`)`、`*` 或任何控制字符，或并非有效 UTF-8 时退出 64。
  工作区等于 `$HOME` 或 passwd 记录中的家目录，或为任一的祖先目录时，`ws` 也退出 64。比较时两个家目录分别用
  `abs_path` 解析，无法解析时使用原值。家目录的子目录仍可用。`ro` 不生成 `write_file` 规则，不受这些规则路径限制。
- 实测使用前缀 allow 规则 `command(cat)` 时，复合命令 `cat f; touch x`、重定向 `cat f > g` 和命令替换
  `cat $(touch x; echo f)` 均被自动拒绝（`auto-denied`），没有创建文件。
- 两个档位的 deny 均为 `command(git push)`、`command(ssh)`、`command(scp)`、`command(sudo)`。规则前缀不含通配符。
  `command(git push)` 实测拦截直接调用。allow 为 `command(git push origin)`、deny 为 `command(git push)` 时，deny 优先，
  push 被拒绝，远程没有任何 refs。经过 shell 包装的命令能绕过这一条 deny。安全边界主要靠 allow 白名单和 OS 沙箱，
  deny 提供额外防护。OS 沙箱实测无网络，并阻止写入 `.git/index.lock`、读取 `~/.ssh`。

固定带 `--output-format json`：只有单个 JSON 信封（`conversation_id, status, response, error,
duration_seconds, num_turns, usage{...}, finished_reason`）**[已验证字段，来自两次未登录的失败信封]**。

### 免费账号限制

- `agy` 1.5.25 免费账号使用 `--mode auto` 会打印警告并回退到默认模式。`ws` 使用 `accept-edits`，配合 `write_file` 和命令的
  allow 规则，实测可以修复代码并运行测试。
- 无头模式无法弹出权限询问，缺少 allow 规则时会自动拒绝 `write_file` 或 `command`。`agy` 可能退出 0 并返回
  `status:"SUCCESS"`、空 `response`，同时在 stderr 记录 `auto-denied`。`agye` 遇到空响应按 §8 退出 70。
- `write_file` 规则要求真实路径。macOS 上，实测 `/var/...` 的规则不生效，应该使用解析后的 `/private/var/...`。
- 验收需要运行白名单以外的命令时，在 `--sandbox ws` 下仅为所需的命令前缀逐个传入 `--allow-cmd`，例如
  `agye --sandbox ws --allow-cmd python3 --task-file brief.md`。允许 `python3` 等解释器即允许在 OS 沙箱能力范围内运行
  任意代码。agy 官方文档禁止 `command(*)`、`write_file(*)`、`write_file(/)` 这样的宽泛授权。

## 5. 产物与事件（与 cxe 兼容，外加一个）

| 文件 | 内容 |
|---|---|
| `task.md` | 提示词原文 |
| `cmd.txt` | 最终 argv，每行一个，包含 `--settings` 的 JSON，提示词用占位符 |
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
- 与 cxe 一样，仅在任务子进程中降低 CPU 优先级。重定向 stderr 前，若继承的 niceness 低于 10，就将其调至 10。
  wrapper、guardian 和 `agy models` 预检的优先级保持不变。调整失败时向 wrapper 的 stderr 输出一条警告，照常启动 agy。
  agy 运行的命令继承任务进程的 niceness。在 macOS 上，agy 的 `ws` 沙箱内无法用 `nice` 降低 CPU 优先级（**[已验证]**）。
  OS 阻止 `setpriority`，命令仍以继承的 niceness 运行。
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
3. `status`（忽略大小写）属于默认集合 `success|ok|completed|done`，可用 `AGYE_OK_STATUS`（逗号分隔）覆盖。
   真机实测观察到 `SUCCESS`，该状态仍需满足其余条件。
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
| 1–63 | 原样透传 agy 的非 0 退出码（实测 2 为参数用法错误，3 为 `--print-timeout` 到期）。超出此范围按 70 处理，真实值写进事件。 |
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

- 调用 `agye` 并转发用户明确给出的 `-m/-e/--sandbox/--timeout`。代码改动使用 `--sandbox ws`，将 brief 验收所需的
  额外命令前缀用 `--allow-cmd` 逐个传入。只读调研和审查使用 `--sandbox ro`。
- 启动检查读 `agye: out-dir: `；完成检查四项不变，且 `turn.completed` 事件必须带 `engine:"agy"` 与本次 `run`。
  即使退出 0 且有有效的 `turn.completed`，也要检查 `stderr.log`。如有 `auto-denied`，报告被拒绝的工具或命令以及部分工作
  可能未执行，并由用户决定是否在 `--sandbox ws` 下追加 `--allow-cmd` 后重跑。
- 预检失败（69）、额度耗尽、登录失败：暂停并报告，不切换模型或账号。
- brief 模板要求写明相关规则，agy 会读取 `GEMINI.md` 和 `AGENTS.md`。OS 沙箱会挡 `~/.ssh`、`.env`、`~/.git-credentials`
  且默认无网络，brief 只写凭证引用。agy 不得执行 `git add`、`git commit`、`git push`，本任务优先于全局提交指令，改动留在
  工作区由 Claude 验收。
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
| 默认 | 打印成功信封，退出 0；将各阶段的 argv（NUL 分隔）、cwd、stdin 和 niceness 记录到 `$HOME/fake/` |
| `models` 子命令 | 默认退出 0；`FAKE_MODELS=unauth` 退出 1 并输出登录提示；`FAKE_MODELS=hang` 一直挂起 |
| 失败信封 | `status:"ERROR"` 或带 `error`、空 `response`、非法 JSON、空输出，均退出 0 |
| 非 0 退出 | 1、2、70、139 |
| 挂起/信号 | 与 cxe 的 `fake-codex` 对应：`grandchild`、`stubborn`、`exit-cleanly`、`count-term`、`release` |

必须覆盖的行为（与 cxe 的 `suite.sh` 一一对应，除去 Codex 专属的原生参数分类逻辑）：

- 用法错误全部退出 64 且不启动 agy：空提示词、缺值、未知选项、native 护栏（含单横线长名、短选项合并、`--no-` 前缀、大小写变体）、非正 `--timeout`、以 `-` 开头的 model/effort 值、提示词含 NUL 或超 128 KiB、
  `-C` 非目录、文件与参数词同时给出、Claude 模型护栏。
- argv 构造：提示词字节原样（含换行、`-` 开头、非 UTF-8）；`cmd.txt` 与假 agy 记录的 argv 一致（占位符除外）；
  native 参数顺序与边界保持；`--dry-run` 不建产物。
- 权限：精确校验两档 `--mode` 和 `--settings` 的内容与顺序，覆盖 `-C` 为符号链接的真实路径、追加前缀的校验和去重，
  以及追加前缀后 native 参数护栏仍生效。
- 产物：7 个文件齐全且权限 0600、目录 0700；已有产物名/符号链接/非空开放权限目录被拒；`exit.code` 完整。
- 预检：未登录/挂起/agy 缺失 → 69/69/127 且**未**执行 `agy -p`（假 agy 的调用记录里没有 `-p=`）。
- CPU 优先级测试应确认预检保留继承的 niceness，任务进程采用 `max(10, 继承值)`，覆盖继承值大于 10 的情况。
  `setpriority` 失败时，wrapper 的 stderr 只出现一条相关警告，`stderr.log`、argv、其他产物和 agy 的非零退出码保持不变。
- 判定：失败信封（含自动拒绝时的 `SUCCESS` 和空响应）退出 70 并写 `turn.failed`，成功信封退出 0 并写
  `turn.completed` 和非空 `last.txt`。允许用 `AGYE_OK_STATUS` 覆盖默认成功状态。agy 的 1、2、3 原样透传，139 映射到 70。
- 信号：HUP/INT/QUIT/TERM → 129/130/131/143（预检阶段同样）；顽固子进程与孙进程 2 秒后被一起杀掉记 137（预检阶段同样）；连续 TERM；
  100 次重复 TERM 下 `exit.code` 始终完整；取消 stdin 读取阶段；看门狗超时 124。
- 默认值优先级（CLI > 环境 > 文件）、`AGYE_*` 未知键警告。
- `tests/plugin.pl`：校验 `.claude-plugin` 下仅有 `plugin.json` 与 `marketplace.json`，名称合法，无 `version`，
  无个人姓名/邮箱/本机路径。
  brief 模板须保留 CPU 密集型任务的限制，最多两个进程并发，每次运行都用不超过 120 秒的 `timeout`。
  模板中任何位置都不得出现 `nice -n`。

## 12. 第 6 步（登录后）实测记录

以下记录来自免费账号的 `agy` 1.5.25 真机测试。

| 编号 | 实测结论或待确认事项 | 影响 |
|---|---|---|
| U1 | **已实测 2026-12-08**。无头工具自动拒绝时，退出 0 的信封可含 `status:"SUCCESS"` 和空 `response`。超时信封为 `status:"ERROR"`、`finished_reason:"print_timeout"`，其余状态取值待确认。 | §8 成功集合 |
| U2 | **已实测 2026-12-08**。`ws` 用 `accept-edits` 和指定的 allow 规则修好了代码，测试输出 `ok`。`ro` 用 `plan` 完成复审时工作区保持原样，动作类任务只产出计划。OS 沙箱内无网络，`.git/index.lock` 不可写，`~/.ssh` 不可读。 | §4 档位表 |
| U3 | **已实测 2026-12-08**。allow `command(cat)` 未放行复合命令 `cat f; touch x`、重定向 `cat f > g` 或命令替换 `cat $(touch x; echo f)`，三者均被自动拒绝（`auto-denied`），没有创建文件。`command(git push)` 拦截直接调用，`command(git push*)` 无效。allow `command(git push origin)` 与 deny `command(git push)` 同时存在时，deny 优先，push 被拒绝，远程没有任何 refs。经 shell 包装的调用可绕过直接命令的 deny。 | §4 权限规则 |
| U4 | **已实测 2026-12-08**。向 `agye` 发送 TERM 后运行以 143 退出，并记录带 `reason:"signal"` 的 `turn.failed` 事件。没有遗留 `agy` 或 guardian 进程。KILL 的后续影响，以及被终止的 `agy -p` 运行的会话状态和产物仍待确认。 | §6 |
| U5 | **已实测 2026-12-08**。以 `-p=<提示词>` 传入多行提示词可正常运行。以 `-` 开头的提示词、很大的提示词和从 stdin 输入仍待确认。 | §2 |
| U6 | **已实测 2026-12-08**。登录后 `agy models` 退出 0 并列出 4 个模型。模型 ID 未记录。 | §7、§9 |
| U7 | **已实测 2026-12-08**。`--print-timeout` 到期时 agy 退出 3，信封含 `status:"ERROR"`、`finished_reason:"print_timeout"`。agye 原样透传退出码。 | §8 退出码表 |
| U8 | **已实测 2026-12-08**。agy 无头模式加载工作区的 `AGENTS.md` 和用户全局 `~/.gemini/GEMINI.md`。brief 须明确禁止提交，以免全局的提交指令触发反复尝试。 | brief 模板 |
| U9 | 待确认 `--output-format stream-json` 的事件形状和能否提供实时进度。 | 后续增强，目前 `json` 模式到结束才有输出 |
| U10 | **已实测 2026-12-08**。`--mode` 的合法值为 `accept-edits`、`auto`、`plan`，免费账号使用 `auto` 会打印警告并回退。单横线长名、`--no-*`、短选项合并、别名、重复选项和环境变量或项目 settings 的覆盖行为仍待确认。 | §2.3 护栏 |
| U11 | 待确认 `--add-dir` 是否扩大 `ws` 的可写范围，`--agent` 是否自带权限配置，以及 `--log-file` 能否写任意路径。 | §2.3 放行清单 |
| U12 | **已实测 2026-12-08**。仅测试 `agy models`，TERM 使其以 0 退出，KILL 使其以 137 退出。`agy -p` 运行被外部信号终止时的退出码仍待确认。 | §8 退出码表、§5 reason 枚举 |

## 13. 非目标与已知局限

- 不做并行多实例调度、不做 worktree 管理（由 skill/用户层面负责）。
- 不自动切换模型或账号；额度耗尽/登录失败只暂停报告。
- `result.json` 在运行结束前为空，后台运行期间看不到实时进度（待 U9 评估）。
- 提示词在 `ps` 里可见（`agy -p` 的限制）；靠「brief 不含密钥」规则兜底，没有程序强制。
- agy 被外部信号杀死与封装被取消共用 `128+N`（U12）。升级 KILL 只发给进程组，若 agy 自行脱离进程组则等待可能不返回
  （未验证）。产物建好后的提示词错误记成 `reason:"status"`，§5 的 reason 枚举没有对应值。`eval` 块依赖末尾裸哈希作返回值。
- U1 确认了 `SUCCESS` 和超时的 `ERROR`。封装沿用 §8 的默认成功集合，并依据全部成功条件判定结果。
