# agye

[English](README.md)

`agye` 以无头模式运行 Antigravity CLI（`agy`），让它在 `cxe` 之外担任第二个工程师。它既是终端 CLI 的封装，也是 Claude Code 插件，保存兼容 `cxe` 的运行产物供 `cxe:task-accept` 验收。

## 安装

`agye` 仅使用 `/usr/bin/perl` 和 Perl 核心模块。正式运行需要 PATH 中有已登录的 `agy`。封装会先运行 `agy models` 检查登录状态。`/agye:task-run` 的自动验收还需要 `cxe` 插件。

**Claude Code 插件**

```sh
claude plugin marketplace add Toolsify/antigravity-exec
claude plugin install agye@antigravity-exec
```

**终端 CLI**

克隆仓库后，在仓库根目录运行以下命令。

```sh
./install.sh --dry-run
./install.sh
```

安装器将 `~/.local/bin/agye` 链接到当前检出仓库中的 `bin/agye`，目标已存在时拒绝安装。请保留该仓库，并将 `~/.local/bin` 加入 PATH，以便直接运行 `agye`。

## 用法

```sh
bin/agye --help
bin/agye --dry-run --sandbox ws --timeout 1h30m 'Review the retry logic'
bin/agye --sandbox ro --task-file brief.md
bin/agye --sandbox ws --allow-cmd python3 --task-file brief.md
printf '%s\n' 'Review the retry logic' | bin/agye --sandbox ro
```

在 Claude Code 中可调用以下命令。

```text
/agye:task-run Review the retry logic
/agye:agye --sandbox ws Add an empty input test to the parser
```

单次任务需要改动时，指定 `--sandbox ws`。封装默认采用 `--sandbox ro`，超时为 `45m`。

如果 `agy` 任务进程继承的 niceness 低于 10，`agye` 会将其调至 10 以降低 CPU 优先级。`agy` 运行的命令继承该值。封装、guardian 和 `agy models` 预检的优先级保持不变。调整失败时，`agye` 在标准错误输出一条警告后继续运行。

## 流水线技能

```text
Request → /agye:task-run → run artifacts → /cxe:task-accept (automatic)
```

- `/agye:task-run <任务>` 由 Claude 记录基线并整理任务说明，再启动一次后台运行。未指定沙箱时，代码改动使用 `ws`，调研、审计和审查使用 `ro`。Claude 交接运行目录、退出码和响应摘要，在完成检查通过后自动调用 `cxe:task-accept`。如果验收结果为 `NEEDS_FIX`，由 Codex 经 `cxe` 执行修复。
- `/agye:agye <任务>` 启动一次后台运行。运行成功后，Claude 审查工作区差异、暂存改动和本次产生的提交。

流水线等待 `agye` 退出，确认 `exit.code` 为 `0`、`last.txt` 非空，并在 `events.jsonl` 中找到可解析的 `turn.completed` 事件。事件的 `engine` 必须为 `agy`，`run` 必须与本次产物目录的末级名称一致。即使退出 `0` 且有有效事件，也要检查 `stderr.log` 中的 `auto-denied`，报告被拒绝的工具或命令以及可能未执行的工作。由用户决定是否在 `ws` 下追加 `--allow-cmd` 后重跑。

## 选项

| 选项 | 用途 |
| --- | --- |
| `-m, --model MODEL` | 向 `agy` 传递 `--model MODEL`。 |
| `-e, --effort EFFORT` | 向 `agy` 传递 `--effort EFFORT`。 |
| `--sandbox MODE` | `ro` 使用 `--sandbox --mode plan`，`ws` 使用 `--sandbox --mode accept-edits` 并添加 `write_file(<工作区真实路径>)` 规则。 |
| `--allow-cmd PREFIX` | 每次指定追加一个命令前缀。仅可通过命令行使用，要求 `ws`，放在任务正文和原生参数分隔符之前。含空格的前缀须加引号。 |
| `-C, --cd DIR` | 在 `DIR` 中运行 `agy`，默认为当前目录。 |
| `--task-file FILE`、任务参数或标准输入 | 选择一种提示词来源。任务参数以空格拼接，文件和标准输入保留原字节。 |
| `--out-dir DIR` | 指定运行目录。可使用新路径、空目录或权限为 `0700` 的非空目录。符号链接或含保留产物名的目录会被拒绝。 |
| `--timeout DUR` | 以严格大于零的 Go duration（如 `30s`、`1h30m`）设置 `agy` 的 `--print-timeout`。 |
| `-- native args…` | 将原生参数按原顺序附在封装生成的参数后。封装会拒绝 `--sandbox`、`--mode`、`--settings` 等由其管理的选项。 |
| `--dry-run` | 逐行打印参数及最终的 `--settings` JSON，在创建产物或启动 `agy` 前退出。 |
| `-h, --help` | 显示用法。 |

## 默认值与优先级

显式命令行选项优先于环境变量，环境变量优先于 `~/.config/agye/defaults.env`。可复制 [defaults.env.example](defaults.env.example) 并取消所需设置的注释。配置文件按字面读取 `KEY=VALUE`，不做 shell 展开，遇到未知键会发出警告。

配置文件支持 `AGYE_MODEL`、`AGYE_EFFORT`、`AGYE_SANDBOX`、`AGYE_OUT_ROOT`、`AGYE_TIMEOUT` 和 `AGYE_OK_STATUS`。默认沙箱为 `ro`，默认超时为 `45m`。模型和推理强度未设置时由 `agy` 决定。默认成功状态为 `success,ok,completed,done`，匹配时忽略大小写。可设置 `AGYE_OK_STATUS` 替换该列表。

## 产物

每次运行会在标准错误输出产物目录，默认路径为 `~/.cache/agye/runs/<时间戳>-<pid>/`。`AGYE_OUT_ROOT` 可更改根目录，`--out-dir` 可直接指定运行目录。目录权限为 `0700`，文件权限为 `0600`。

| 文件 | 内容 |
| --- | --- |
| `task.md` | 提示词原文。 |
| `cmd.txt` | 最终参数，每行一个，提示词以 `-p=<task.md>` 占位。 |
| `result.json` | `agy` 的原始标准输出，正常情况下为一个 JSON 信封。 |
| `events.jsonl` | 封装生成的 JSONL 事件，成功记录 `turn.completed`，失败记录 `turn.failed`。 |
| `last.txt` | 信封中的响应（如有）。 |
| `stderr.log` | 登录预检和 `agy` 的诊断输出。 |
| `exit.code` | 封装的数字退出码，末尾有换行。 |

## 退出码

`agye` 按失败关闭原则判定结果。只有运行未取消、看门狗未超时、`agy` 退出 `0`，且结果是有效的 JSON 对象、`status` 在成功集合内、`error` 为空或缺失并含非空白 `response` 时，封装才会以 `0` 退出。即使 `agy` 返回 `SUCCESS`，空白响应仍会被判为失败。

从上到下取第一条符合的结果。

| 退出码 | 含义 |
| --- | --- |
| `128+N` | 被信号 N 取消。HUP、INT、QUIT、TERM 分别为 `129`、`130`、`131`、`143`，升级到 KILL 为 `137`。 |
| `124` | 看门狗超时。 |
| `127` | 找不到 `agy`。 |
| `69` | 登录预检失败。 |
| `64` | 用法错误。 |
| `74` | 封装自身的 I/O 或 guardian 故障。 |
| `1`–`63` | 原样传递 `agy` 的非零退出码。实测 `2` 表示参数用法错误，`3` 表示 `--print-timeout` 到期。超出此范围的 `agy` 普通退出码映射为 `70`，原始值记录在事件中。 |
| `70` | `agy` 退出 `0`，但结果检查失败，例如状态不在成功集合内、含错误、响应为空或 JSON 无效。 |
| `0` | 成功。 |

## 已知边界

- 两个档位都内置只读命令白名单，包含 `ls`、`cat`、`head`、`tail`、`wc`、`grep`、`pwd`、`git status`、`git diff`、`git log` 和 `git show`。两个档位的 deny 列表均为 `command(git push)`、`command(ssh)`、`command(scp)` 和 `command(sudo)`。deny 规则优先于匹配的 allow 规则。经 shell 包装的调用可绕过针对直接调用的 deny，主要安全边界是 allow 白名单和 OS 沙箱。
- 前缀 allow 规则只匹配命令前缀，Git 的 `--output` 仍可写入工作区，因此 `ro` 采用只读策略，流水线在运行后与基线比较以检测工作区变化。Git 工作区比较 `git status --short`，其他工作区比较文件清单，并报告可能违反 `ro` 的差异。
- `--allow-cmd` 拒绝以 `sh`、`env` 和 `xargs` 等 shell 或启动器名称开头的前缀，也拒绝 `git push` 前缀。首词阻止列表只覆盖部分命令，因此在 `ws` 下，每项 `--allow-cmd` 都应视为允许在 OS 沙箱内任意执行命令，仅使用用户审慎选择并明确授权的前缀。
- 提示词会出现在进程参数中，请只写凭证引用。无头模式会自动拒绝缺少授权的工具和命令，JSON 输出在运行结束后可用。

## 测试

在仓库根目录运行以下命令。

```sh
sh tests/run.sh
/usr/bin/perl tests/plugin.pl
```

测试套件使用隔离的临时 HOME，并将 `tests/fake-agy` 作为 `agy` 放入 PATH。套件检查参数处理、权限、默认值、产物、登录预检结果、退出码、取消操作和安装器 dry-run。插件测试检查清单、发布文件和双语 README。

## 验证状态

**自动化测试使用假的 `agy`。** 2026-12-08 使用一个免费账号对真实 `agy` 1.5.25 进行了探测。添加相应的 allow 规则后，`ws` 成功修改了代码并运行已授权的测试。`ro` 完成审查时工作区保持原样，收到改动任务时只产出计划。[接口规格](docs/spec.zh-CN.md)第 12 节还记录了无头模式的权限拒绝、TERM 取消、登录预检和打印超时。

**真实 `agy` 待确认的事项**

- 除已观察到的 `SUCCESS` 和超时 `ERROR` 之外的状态值。
- KILL 的后续影响，被终止的 `agy -p` 运行的会话状态和产物，以及 `agy -p` 收到外部信号时的退出码。
- 以 `-` 开头的提示词、很大的提示词和从标准输入读取的提示词。
- `--output-format stream-json` 的事件形状及是否支持实时进度。
- 单横线长名、`--no-*`、短选项合并、别名、重复选项，以及环境变量或项目 settings 的覆盖行为。
- `--add-dir` 是否扩大 `ws` 的可写范围，`--agent` 是否自带权限配置，`--log-file` 能否写任意路径。

探测未记录模型 ID。`agy` 脱离进程组后的行为也有待确认，详见[接口规格](docs/spec.zh-CN.md)第 12 节。

## 许可证

[MIT](LICENSE) © 2026 Toolsify 和 agye contributors。
