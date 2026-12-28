# ForceDuoApp
Force iPhone Duo's application use latest SDK to adaptive and supports iPhone Duo, normally it just fall back to iPad UI

> [!NOTE]
> For anyone gettings issue like E01a, please make sure your signing provision file is matching exactly the bundle id it gives, otherwise it will always error (needed for siri bug thing) OR just use Sideloadly/Altstore.
> **Version 2.1**: works without iCloud Drive.
> **Version 2.0** added [hotd0g](#credit) (sandbox escape for iOS 15.0 – 27.3), so Force Duo now works on **iOS 27.3 beta 2 and later, up to 27.3 RC and 27.3 final**.
> worse_query (patched in 27.3 beta 2) is kept as a fallback for older builds.

# 简体中文介绍

Force Duo 可以把旧 SDK 构建的应用在 LaunchServices 缓存里标记为新 SDK，让应用在 iPhone Duo 上按新界面适配，而不是退回 iPad 风格界面。

## 本 fork 的改动

- 完整简体中文汉化，应用内可切换简体中文 / English / Tiếng Việt。
- 界面统一：应用列表为默认首页，概览为第二个 tab，使用系统 tab bar 并支持左右滑动切换；内屏、外屏共用同一套界面，不再有侧边栏层级和多余的返回按钮。
- 目标 SDK 可选：默认跟随当前系统版本，可在概览页点选 27.0 至当前系统版本之间的任意版本，系统升级后可选范围自动扩大。
- 开关按实际强制状态同步：已强制的应用默认开、待更改默认 0；拨动开关才计入待应用，点悬浮框左侧可查看待更改列表并逐条或全部移除。
- 恢复标签显示具体版本号，并区分真实原始记录与猜测值。

## 签名要求（重要）

- 必须使用证书 ID 作为本应用的 Bundle ID 来签名，描述文件（provisioning profile）必须与该 Bundle ID 完全一致，否则会出现 E01a 之类错误。
- 签名时必须开启 App Groups。
- 可用 Sideloadly、AltStore、SideStore 或其他签名工具安装未签名 IPA。
- 不需要 iCloud Drive。

## 使用方法

1. 在应用列表打开旧版 SDK 应用的开关（或用「选择」全选旧版应用）。
2. 点「应用」写入，完成后点「注销 SpringBoard」让应用加载新界面，无需重启。
3. 关掉已强制应用的开关再应用，即恢复其原始 SDK。

## 致谢

- 原作者 34306（上游仓库 34306/ForceDuoApp）。
- hotd0g 作者 Simon Münch（lostfnm），GPL-3.0。
- worse_query 作者 Taj C（forcequit），GPL-3.0。

本项目整体采用 GPL-3.0 许可，见 `LICENSE`。

# Install
Download `ForceDuo-2.1-unsigned.ipa` from Releases and sign it with Sideloadly, AltStore, SideStore or any other tool.
- iCloud Drive is **not** required: hotd0g forges its request from an iCloud Drive item when there is one. If there is none, or siriactionsd refuses it, Force Duo switches to a hidden file in its own Documents folder automatically.

# Story

Haizz, once again, some of my private bug got burned in the wild. I also found this bug on 24/07/2026 and reported it to Apple on 30/07/2026.

Then the bug (worse_query got burned by forcequit and hotd0g burned by lostfnm, yeah, i also found it on Jul/Aug too :P) and I think it's a time to release how to do it and then i saw someone do the app with automatically patch instead of doing it by my deadass old school way, check the original post [here](https://www.reddit.com/r/sideloaded/comments/1xvhqh4/release_experimental_duo_sdk_remove_the_black/).

I actually do it myself on Genshin Impact by using this bug (worse_query) already for a while, [check this](https://x.com/Little_34306/status/2118348221147992214?a=jNEfqdbm-pyJBUv4170)!

So this is the release post!
Demo (Apple Store app now support iPhone Duo)!
![demo](IMG_1038.PNG)


# Credit
- hotd0g by Simon Münch (lostfnm), GPL-3.0: sandbox escape through siriactionsd + PhotosFileProvider (iOS 15.0 – 27.3 RC)
- [worse_query](https://github.com/forcequitOS/worse_query) by Taj C (forcequit), GPL-3.0
- that reddit post guy
- me

# License
Force Duo includes hotd0g and worse_query, both GPL-3.0, so the whole app is released under the GPL-3.0 (see `LICENSE`).
