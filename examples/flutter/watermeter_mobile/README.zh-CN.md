# WaterMeter Mobile：安卓与苹果水表演示

[English](README.md) · [水表识别官网](https://watermeterai.com/zh-cn) · [免费获取API Key](https://watermeterai.com/zh-cn/api-keys) · [中文API文档](https://watermeterai.com/zh-cn/api-docs)

一个Flutter项目覆盖安卓与苹果：拍照或选择水表图片，调用水表API，对照原图核查读数，单独保存人工确认值。服务当前支持指针表、机械数字表，不承诺LED表识别。

**欢迎先到[watermeterai.com](https://watermeterai.com/zh-cn)体验识别。[免费注册](https://watermeterai.com/zh-cn/login?flow=register)并登录后，即可免费创建API Key接入手机端。普通免费账号每天20次，与官网及所有客户端共用额度，未用完不累积，特殊账号按实际额度执行。** 本应用不会额外发放次数。

这是**测试预览版**。云端实际编译、模拟API测试、界面测试及iPhone模拟器流程作为构建门槛；真实相机、生产账号识别、真机权限、HEIC照片及不同机型仍需另行实测，不能把模拟读数算作识别准确率。仓库所有者的电脑无需安装手机SDK或模拟器，编译工具放在GitHub云端。

## 下载与操作

打开[GitHub发布页](https://github.com/tankfly2024/water-meter-ai-api-examples/releases)，选择最新的 **WaterMeter Mobile** 测试预览：

- `watermeter-mobile-android-debug.apk`：安卓调试签名测试包，不是商店正式发行包。下载后按系统提示允许从相应来源安装。
- `watermeter-mobile-ios-simulator.zip`：给Mac/Xcode的iPhone模拟器使用的未签名`.app`。**不是IPA，不能直接安装到iPhone。** 真机签名、TestFlight或App Store分发需另行落实账号和证书。
- `watermeter-mobile-source.zip`：包含完整安卓/苹果原生工程、Dart源码及依赖锁文件。
- `demo-en.png`、`demo-zh.png`：在模拟器中运行本应用所得的界面截图，演示使用明确标记的示意图和预设值，不是真实云端识别案例。
- `SHA256SUMS-mobile.txt`：发行文件的完整性校验表。

默认英文，可切换中文。安卓和iOS均预填公开演示Key `wm_demo111111111`，启动自动连接只查额度，不上传图片。输入框明文显示，查询过程中也可修改；结束或停止查询后点“连接”应用新Key，连接成功不清空内容。拍照或从相册选择图片，核对预览后再点“识别水表”上传。离线示意图演示使用预设值，不调用识别API。

## 保存、异常与隐私

预置Demo Key是公开的共享演示凭据，全部使用者合计每天20次、每分钟最多2次提交、同时1个任务，额度与云端记录共用，请使用公开例图。自己的Key同样明文显示，仅保留在运行内存，不写入任务文件、源码或日志；重启恢复公开演示默认值。照片保存在APP私有目录，供历史和重启复核使用，不另存系统相册。请保护设备及其备份；旧版未保存的原图无法恢复。

任务编号、图片摘要、AI读数、人工确认值、质量原因和历史保存到应用支持目录，不含用户自己的Key。原单条记录支持迁移；上传前刷新文件并原子替换，损坏或未完成写入时阻止直接重新上传。备份可能包含照片和这些记录，并非加密秘密存储。

每次持续查询最多2分钟，超时或重启后可继续GET查询已有任务，不重复上传。显示服务离线提示、查询时长及最近服务器响应；“停止查询”只停止本页等待，不取消云端任务。提交不确定时先核查官网历史再决定是否清除本地记录。完全相同的照片复用上次结果。服务器可能返回历史缓存，资源等待也可能被网站统一标为running；有读数不代表刚完成了新推理。

支持20MB以内的JPEG、PNG、WEBP。选择器会请求调整图片尺寸和质量；HEIC/HEIF先在本机转换为JPEG，不支持该格式的系统会提示重新拍照或改选JPEG。读数单位不自动推断或换算；质量拦截和失败不会生成有效AI值，手工填写的值明确属于人工确认。

## 构建

GitHub源码目录保存应用与原生工程生成脚本；[云端工作流](../../../.github/workflows/mobile-preview.yml)只在云端安装固定Flutter版本，生成安卓/苹果工程，运行检查、测试、安卓构建与iPhone模拟器流程。经授权的提交消息带`[mobile-preview]`时，两端任务通过后才发布预览；构建不调用生产识别API，不需要真实服务Key。

已经安装Flutter的开发者可运行：

```bash
python3 tool/bootstrap.py --target /your/new/mobile-build
cd /your/new/mobile-build
flutter analyze
flutter test
flutter build apk --debug
# 苹果端需在具备Xcode的Mac上：
flutter build ios --simulator --debug
```

生成目录必须是源码目录之外的新目录，不覆盖已有工程。下载的完整源码ZIP已含`android/`和`ios/`，可直接`flutter pub get`后执行检查与构建，无需再次生成。云端仍有实际编译环境，手机端不带识别模型。

## 0.2版流程与演示配置

- 人工输入按照片独立管理，历史保留已完成记录、原图、AI值、人工值及任务编号。当前预览以API输入、拍照/相册和读数显示为主，不扩大CSV工作范围。
- 云端明确结束但失败或没有可靠读数时可手动重试，可能再次消耗次数。提交未知仍不自动重传，已有任务只恢复查询。质量原因会保留并显示拍摄建议。
- 进程存活期间后台继续查询，回前台恢复未完成任务。完成提醒需用户点击按钮申请手机通知权限；系统挂起或停止进程时不保证持续后台执行，重新打开恢复已有任务。拒绝通知不影响识别和保存。
- 安卓启动会找回系统回收期间遗失的相机结果，先预览再由用户上传。iOS通过Swift通道进行本机JPEG转换和可选完成提醒；云端iPhone模拟器以PNG转JPEG验证通道，不等于HEIC真机格式或相机权限已验收。
- 两端默认使用同一个公开演示Key；可用`WATERMETER_DEMO_API_KEY`及`WATERMETER_DEMO_LABEL`构建参数覆盖，例如`flutter build ios --simulator --debug --dart-define-from-file=/private/mobile-demo.defines.json`。不把个人或管理员Key预置进安装包。自动化测试关闭默认自动连接或使用模拟传输，不访问生产识别API。
- 安卓调试包使用`.preview`后缀，与原程序并列安装，不卸载或读取原应用沙箱。旧记录迁移用于同一包名的数据升级。已有0.1版发布包不自动包含本次源码改进。

### 任务等待提示（0.2.2）

APP按已确认的排队、资源等待、服务准备和处理阶段说明状态；超过60秒增加等待提示，不重新上传。重开沿用原任务计时，过期状态显示未知；两分钟查询上限只停止查询，服务器任务仍保留。公开文案不展示内部诊断信息。
