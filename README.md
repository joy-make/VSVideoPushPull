# VSVideoPushPull

一个基于 Swift 的视频推拉流应用，支持 H.264 和 H.265 (HEVC) 编码格式。

## 功能特性

- ✅ **视频推流**: 使用 AVCaptureSession 采集摄像头视频并编码推流
- ✅ **视频拉流**: 接收网络视频流并解码渲染
- ✅ **H.264 编码**: 支持硬件加速的 H.264 编解码
- ✅ **H.265 编码**: 支持硬件加速的 H.265 (HEVC) 编解码
- ✅ **实时预览**: Metal GPU 加速的视频渲染
- ✅ **编码器切换**: 界面上可实时切换 H.264/H.265 编码格式

## 技术架构

### VideoPusher (推流端)
- 使用 AVCaptureSession 进行视频采集
- 使用 VideoToolbox 进行硬件编码 (H.264/H.265)
- 使用 Network.framework 进行 TCP 数据传输
- 支持 SPS/PPS (H.264) 和 VPS/SPS/PPS (H.265) 参数集提取

### VideoPuller (拉流端)
- 使用 Network.framework 监听并接收数据
- 使用 VideoToolbox 进行硬件解码 (H.264/H.265)
- 使用 Metal 进行 GPU 加速渲染
- 支持抖动缓冲以平衡延迟和流畅度

### MetalVideoRenderer (渲染器)
- Metal GPU 加速渲染
- 自动调整视频宽高比
- 高效的纹理缓存管理

## 使用说明

1. 运行应用后，会自动开始推拉流（默认使用 H.264 编码）
2. 顶部显示推流预览（摄像头画面）
3. 底部显示拉流显示（接收到的视频流）
4. 使用界面上的分段控件切换 H.264/H.265 编码格式
5. 使用开关按钮控制推拉流的启停

## 编码格式说明

### H.264 (AVC)
- 标准视频编码格式，兼容性好
- 参数集: SPS (Sequence Parameter Set), PPS (Picture Parameter Set)
- NAL单元类型: IDR帧类型 = 5

### H.265 (HEVC)
- 新一代高效视频编码，压缩率更高
- 参数集: VPS (Video Parameter Set), SPS, PPS
- NAL单元类型: IDR帧类型 = 19, VPS类型 = 32, SPS类型 = 33, PPS类型 = 34

## 系统要求

- iOS 13.0+
- 支持硬件编解码的设备
- 前置摄像头

## 注意事项

- 推流和拉流使用 TCP 通信，端口 8090
- H.265 编码需要设备支持 HEVC 硬件编解码
- 推流端和拉流端必须使用相同的编码格式
