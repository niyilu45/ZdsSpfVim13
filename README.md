# spf13-vim Windows 离线部署包

这个文件夹包含当前电脑上的 spf13-vim 配置、全部插件、个人配置，以及 Vim 8.1（32 位）运行环境。插件和 Vim 运行时的数千个小文件已经封装在单个 `payload.zip` 中，以加快 GitHub 下载包的解压和电脑间复制；可维护配置保留在 `config` 目录中。

## 在另一台 Windows 电脑上安装

1. 将整个 `spfvim13` 文件夹复制到目标电脑，不能只复制 `install.bat`。
2. 双击运行 `install.bat`。
3. 等待 `payload.zip` 完整性校验、解包和部署结束。
4. 如果安装程序提示已添加 PATH，请关闭并重新打开命令提示符或 PowerShell。
5. 输入 `vim`，或运行 Vim/gVim。

安装不需要管理员权限。

Caps Lock→左 Ctrl 是包内可选功能，并且默认安装。若不需要，直接双击 `install-no-caps.bat`；也可以在 PowerShell 中运行：

`powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\install.ps1 -SkipCapsCtrl`

## 安装程序会做什么

- 校验 `payload.zip`，发现下载或复制损坏时会停止。
- 在可恢复的临时目录中展开配置、插件和 Vim 文件。
- 将 spf13-vim 配置部署到当前用户目录。
- 将插件部署到 `%USERPROFILE%\.vim`。
- 默认安装一个很小的 Caps→Ctrl 助手；它只接受 `vim.exe`/`gvim.exe`，并随对应 Vim 退出。
- 在 ConEmu 中运行 `vim.exe` 时，映射只在启动 Vim 的 ConEmu 窗口位于前台时生效；切走后立即恢复 Caps Lock。
- 安装器会实际检查找到的每一个 `vim.exe`，并在屏幕上打印版本、功能以及选择或跳过的原因；不会因为 PATH 中较旧的 Vim 7.3 排在前面而误用它。
- Vim 7.4 或更高版本、UTF-8/多字节支持是必需条件；默认 Caps→Ctrl 功能还需要 Vim 的任务支持。
- 如果电脑已有兼容 Vim，就继续使用它；如果没有，就把随包附带的 Vim 安装到：
  `%LOCALAPPDATA%\Programs\spf13-vim\vim81`
- 安装附带 Vim 时，会把该目录加入当前用户的 PATH。
- 部署完成后执行一次静默启动检查。

## Python 检查与补全

- 保存 Python 文件时不再自动运行 Pylint、Flake8 或 Python-mode 的重复检查，因此不再提示关键字参数等号两边的空格或变量名不符合 `snake_case`。不会改写变量名或参数格式。
- Vim 8.0.0902 及以上且支持后台任务时，使用 PATH 中的 `python` 或 `python3` 在后台检查语法，不执行被编辑的代码。语法错误仍会标在对应行，修正并保存后清除。没有可用解释器时跳过。可在 `~/.vimrc.before.local` 加入 `let g:spf13_python_async_check = 0` 关闭后台检查。
- 没有 Lua（包括包内 Vim 8.1）或 Vim 版本达到 8.2.1066 时，跳过旧版 neocomplete。插入模式下用 `Ctrl+N` / `Ctrl+P` 补全单词，`Ctrl+K` 展开代码片段。Git Bash 自带的 Vim 不加载依赖嵌入式 Python 的 Python-mode。

### Python 文件出现 `redrawtime exceeded, syntax highlighting disabled`

按 `Esc`，输入 `:SyntaxFix` 后回车。它只对当前 Python 缓冲区启用轻量高亮并执行 Vim 原生重绘，不修改文件，也不改变 `Ctrl+L` 的窗口切换快捷键。

安装包默认使用 Vim 自带的 Python 高亮，不叠加彩虹括号。打开大文件或密集数据时会限制向前查找语法上下文的范围。普通 Python 行最多高亮到第 800 列，密集数据为 400 列，执行 `:SyntaxFix` 后为 240 列。极长的多行字符串可能需要从起始位置重新查看。其他语言的设置不变。

## 中文编码兼容（Windows 10/11）

- Vim 内部和新建文件统一使用 UTF-8。
- 打开已有文件时会自动识别 UTF-8、带 BOM 的 UTF-16、GB18030、GBK/CP936 和 Big5。
- 不再把 Windows 终端编码固定为西欧 `cp850`，可适配中文或英文版 Windows 10/11、Windows Terminal、Git Bash 和传统控制台。
- 原生 Windows Vim 在 ConEmu 中启动时会临时把控制台切换为 UTF-8（65001），退出 Vim 时自动恢复此前的代码页，避免影响同一窗口中的其他程序。
- 空白符和状态栏使用 ASCII 字符，避免部分字体或 `ambiwidth=double` 环境触发 `E474: Invalid argument: listchars`。
- gVim 会从新宋体、宋体、微软雅黑中选择目标电脑可用的中文字体。
- Windows/ConEmu 启动 Vim 时，不再因当前目录不是 Git 仓库显示 `not a git repository`，也不会调用 Windows 不提供的 `uname`。
- Python 语法检查会按 UTF-8 或文件头部的 `coding:` 声明读取源码，不再错误地使用系统 GBK 编码而触发 `UnicodeDecodeError`。

如果文字显示成方框而不是乱码，表示目标电脑缺少中文字体。请在 Windows“可选功能”中安装中文补充字体，或使用支持中文字体的 Windows Terminal/gVim。

### Vim 8.1 在 ConEmu 中打开后整屏空白

安装器检测到 ConEmu 和原生 Vim 8.1 时，会为 ConEmu 的 Git Bash 和使用标准用户 XML 设置的 CMD 标签页配置 `vim`。完全关闭并重开 ConEmu 后，直接输入 `vim` 或 `vim 文件名` 即可。ConEmu 会自动打开一个 Vim 标签页，并对这次启动跳过 `ConEmuHk`。旧启动文件与 Vim 配置一起备份。

如果 ConEmu 的 CMD 标签页采用注册表或便携版自定义设置，可在 ConEmu **Settings → Environment** 添加下面这行，把路径换成普通 CMD 中能正常运行的 Vim 8.1：

```bat
alias vim="C:\Program Files (x86)\Vim\vim81\vim.exe" -new_console:nh0i $*
```

如果无配置启动能显示、加载配置后才空白，可以在 Vim 启动参数中临时加入 `--cmd "let g:spf13_skip_conemu_codepage = 1"`，排查代码页切换。

## 安装被中断时

安装程序采用“先暂存、后切换”的方式：

- 在校验和解包暂存文件期间，原有 Vim 配置不会被改动。
- 正式切换前会写入恢复记录，再备份旧配置。
- 如果断电、强制关机、误关窗口或进程被终止，直接再次运行 `install.bat`。
- 下次运行会识别未完成的事务，自动清理未完成的暂存文件，或恢复中断前的旧配置，然后重新安装。
- 同一用户不能同时运行两个安装程序，避免互相覆盖。
- Caps→Ctrl 助手也由同一事务部署；安装中断时不会留下半成品。

安装期间请保留足够空间。因为会先暂存完整插件，建议目标电脑的用户目录所在磁盘至少有 500 MB 可用空间；如果电脑已经存在一套较大的 Vim 插件，建议预留更多空间用于备份。

## 安装失败时怎么看原因

- Vim 启动或编码验证失败时，安装器会把 Vim 路径、退出码、实际编码设置、`v:errmsg` 和插件原始输出完整打印在当前窗口中。
- 双击批处理安装时，失败窗口会停住，不需要再去日志文件里找错误。
- 同一份信息还会额外保存到 `%USERPROFILE%\spf13-vim-install-error.log`；该路径固定，并且不会在自动回滚时被删除。

## 旧配置备份

如果目标电脑已经有 Vim 配置，安装程序不会直接删除它们，而是先移动到：

`%USERPROFILE%\spf13-vim-backups\日期-时间`

备份可能包括：

- `_vimrc`
- `.vimrc`
- `.vimrc.before`
- `.vimrc.bundles`
- `.vimrc.local`
- `.vim`

需要恢复时，先关闭 Vim，再将相应备份文件复制回用户目录。

## 注意事项

- 这是当前环境的离线快照，插件不会在安装时访问网络。
- 包内 Vim 为当前电脑使用的 Vim 8.1 32 位版本。目标电脑已有兼容的较新 Vim 时，安装程序不会覆盖它；存在不兼容的旧 Vim 时，包内 Vim 会被放到用户 PATH 最前面。
- 不要修改或删除 `payload.zip`、`manifest.sha256`、`install.ps1`。
- Caps→Ctrl 不修改注册表或全局键盘映射；支持 Windows 10/11、gVim 以及 ConEmu 中的 Vim，切换到其他应用后 Caps Lock 保持原功能。
