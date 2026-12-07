# agye

`agye` 以无头模式运行 Antigravity CLI（`agy`），将结果保存为兼容 `cxe:task-accept` 的任务产物。封装使用系统 Perl 和核心模块。

## 使用

```sh
bin/agye --help
bin/agye --dry-run --sandbox ws --timeout 1h30m '检查当前项目'
bin/agye --sandbox ro --task-file brief.md
```

实际任务要求 PATH 中有已登录的 `agy`，封装先运行 `agy models` 检查登录。提示词可来自参数、任务文件或标准输入。提示词会出现在进程参数里，请只写凭证引用。

默认使用 `ro` 和 `45m`。`ws` 用于工作区代码任务，两个档位的实际权限仍待验证。可参考 `defaults.env.example` 配置 `~/.config/agye/defaults.env`，优先级为命令行、环境变量、配置文件。超时使用 Go duration 写法。

## Claude Code 插件

- 用 `/agye:task-run <任务>` 让 Claude 整理任务说明并委派给 Antigravity。未指定沙箱的代码改动使用 `--sandbox ws`，调研、审计和审查使用 `--sandbox ro`。成功后自动调用 `cxe:task-accept` 验收，因此需要安装 `cxe` 插件。
- 用 `/agye:agye <任务>` 启动一次任务，由 Claude 审查差异和提交。agye 默认使用 `--sandbox ro`（只读）。需要编辑时显式传入 `--sandbox ws`，例如 `/agye:agye --sandbox ws 为解析器添加空输入测试`。

## 产物

每次运行在标准错误输出产物目录，默认位于 `~/.cache/agye/runs/`，也可用 `--out-dir` 指定。目录包含 `task.md`、`cmd.txt`、`result.json`、`events.jsonl`、`last.txt`、`stderr.log` 和 `exit.code`。同时检查 `exit.code` 为 `0` 且本次运行的末尾事件为 `turn.completed`，即可确认封装判定成功。

## 链接与测试

`sh install.sh --dry-run` 预览链接。`sh install.sh` 将 CLI 链接到 `~/.local/bin/agye`，目标已存在时退出。`sh tests/run.sh` 用假 `agy` 在隔离的临时 HOME 中测试。
