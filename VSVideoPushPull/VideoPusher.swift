//
//  VideoPusher.swift
//  VSVideoPushPull
//
//  Created by joy on 2026/3/27.
//
//  视频推流模块 - 负责采集、编码和发送视频流
//
//  主要功能：
//  1. 视频采集 - 使用AVCaptureSession采集摄像头视频
//  2. 视频编码 - 使用VideoToolbox进行H.264硬件编码
//  3. 参数集提取 - 从编码器提取SPS/PPS参数集
//  4. 网络发送 - 使用Network.framework发送编码后的视频数据
//  5. 本地预览 - 提供摄像头预览层
//

import Foundation
import AVFoundation
import VideoToolbox
import Network
import SystemConfiguration.CaptiveNetwork
import UIKit

/// 视频推流器 - 负责视频采集、编码和推流
class VideoPusher: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    
    // MARK: - 视频采集相关属性
    
    /// 视频采集会话 - 管理摄像头输入和输出
    private var captureSession: AVCaptureSession?
    
    /// 视频数据输出 - 接收原始视频帧
    private var videoOutput: AVCaptureVideoDataOutput?
    
    /// 预览层 - 用于本地显示摄像头画面
    private var previewLayer: AVCaptureVideoPreviewLayer?
    
    // MARK: - 编码相关属性
    
    /// 视频压缩会话 - VideoToolbox的硬件编码器
    private var compressionSession: VTCompressionSession?
    
    // MARK: - 网络相关属性
    
    /// TCP连接 - 连接到拉流端服务器
    private var connection: NWConnection?
    
    /// 连接就绪标记 - 标记TCP连接是否已建立
    private var connectionReady = false
    
    /// 发送队列 - 缓存待发送的视频数据
    private var sendQueue: [Data] = []
    
    /// 上次提取的SPS参数集
    private var lastSPS: Data?
    
    /// 上次提取的PPS参数集
    private var lastPPS: Data?
    
    /// 上次提取的VPS参数集（H.265专用）
    private var lastVPS: Data?
    
    /// 标记是否有待发送的参数集
    private var paramsPendingToSend = false

    /// 标记参数集是否已提取
    private var paramsExtracted = false
    
    /// 当前使用的编码器类型
    private var codecType: VideoCodecType = .h264
    
    // MARK: - 队列
    
    /// 采集队列 - 处理摄像头数据采集
    private let captureQueue = DispatchQueue(label: "com.videopushpull.capture")
    
    /// 网络队列 - 处理网络IO操作
    private let networkQueue = DispatchQueue(label: "com.videopushpull.network")
    
    override init() {
        super.init()
        
        // 预创建预览层（不启动采集）
        setupPreviewLayer()
    }
    
    /// 设置编码器类型
    /// - Parameter codecType: 编码器类型（H.264或H.265）
    func setCodecType(_ codecType: VideoCodecType) {
        if self.codecType != codecType {
            print("编码器类型从 \(self.codecType == .h264 ? "H.264" : "H.265") 切换到 \(codecType == .h264 ? "H.264" : "H.265")")
        }
        self.codecType = codecType
        print("编码器类型已设置为: \(codecType == .h264 ? "H.264" : "H.265")")
    }
    
    private func setupPreviewLayer() {
        if captureSession == nil {
            captureSession = AVCaptureSession()
            captureSession?.sessionPreset = .high

            // 获取视频设备
            if let videoDevice = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front) {
                do {
                    let videoInput = try AVCaptureDeviceInput(device: videoDevice)
                    if captureSession?.canAddInput(videoInput) ?? false {
                        captureSession?.addInput(videoInput)
                    }
                } catch {
                    print("视频采集初始化失败: \(error)")
                }
            }

            // 创建预览层
            previewLayer = AVCaptureVideoPreviewLayer(session: captureSession!)
            previewLayer?.videoGravity = .resizeAspectFill
        }
    }
    
    func start() {
        // 清空旧的参数集，确保每次启动都重新提取
        lastSPS = nil
        lastPPS = nil
        lastVPS = nil
        paramsExtracted = false
        print("编码器启动，参数集已清空，将重新提取")

        // 在后台线程重新创建并启动捕获会话
        captureQueue.async {
            // 先停止旧的采集会话
            if let session = self.captureSession, session.isRunning {
                print("停止旧的采集会话")
                session.stopRunning()
            }

            // 重新创建采集会话
            self.setupCaptureSession()
        }

        setupEncoder()
        setupNetwork()
    }
    
    func getPreviewLayer() -> AVCaptureVideoPreviewLayer? {
        return previewLayer
    }
    
    private func setupCaptureSession() {
        // 实现视频采集功能
        guard let captureSession = captureSession else {
            print("捕获会话未初始化")
            return
        }

        // 移除旧的视频输出
        if let oldOutput = videoOutput {
            captureSession.removeOutput(oldOutput)
            print("已移除旧的视频输出")
        }

        // 创建新的视频输出
        let newOutput = AVCaptureVideoDataOutput()
        newOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)]
        newOutput.alwaysDiscardsLateVideoFrames = true

        // 设置视频数据输出的代理
        newOutput.setSampleBufferDelegate(self, queue: captureQueue)
        videoOutput = newOutput

        // 添加视频输出
        if captureSession.canAddOutput(newOutput) {
            captureSession.addOutput(newOutput)
            print("视频输出已添加到采集会话")
        } else {
            print("无法添加视频输出到采集会话")
            return
        }

        // 开始采集
        captureSession.startRunning()
        print("采集会话已启动")
    }
    
    private func setupEncoder() {
        // 实现H.264/H.265编码器
        let width = 1280
        let height = 720
        
        var session: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(width),
            height: Int32(height),
            codecType: codecType.codecType,
            encoderSpecification: nil,
            imageBufferAttributes: nil,
            compressedDataAllocator: kCFAllocatorDefault,
            outputCallback: { (outputCallbackRefCon, sourceFrameRefCon, status, infoFlags, sampleBuffer) in
                guard let sampleBuffer = sampleBuffer else {
                    print("编码器回调：sampleBuffer为nil")
                    return
                }

                // 获取 pusher 引用
                let pusher = Unmanaged<VideoPusher>.fromOpaque(outputCallbackRefCon!).takeUnretainedValue()

                // 首次回调时打印日志
                if pusher.lastSPS == nil && pusher.lastPPS == nil {
                    print("编码器首次回调：开始处理第一帧")
                }

                // 判定是否关键帧，并提取/缓存参数集（VPS/SPS/PPS for H.265, SPS/PPS for H.264）
                var isKeyframe = false
                if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[CFString: Any]],
                   let first = attachments.first {
                    isKeyframe = (first[kCMSampleAttachmentKey_NotSync] as? Bool) == false
                }

                if let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer) {
                    if pusher.codecType == .h264 {
                        // H.264参数集提取（SPS/PPS）
                        var spsPointer: UnsafePointer<UInt8>?
                        var spsSize: Int = 0
                        var ppsPointer: UnsafePointer<UInt8>?
                        var ppsSize: Int = 0
                        var parameterSetCount: Int = 0
                        
                        let statusSPS = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(formatDesc, parameterSetIndex: 0, parameterSetPointerOut: &spsPointer, parameterSetSizeOut: &spsSize, parameterSetCountOut: &parameterSetCount, nalUnitHeaderLengthOut: nil)
                        let statusPPS = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(formatDesc, parameterSetIndex: 1, parameterSetPointerOut: &ppsPointer, parameterSetSizeOut: &ppsSize, parameterSetCountOut: &parameterSetCount, nalUnitHeaderLengthOut: nil)
                        
                        if statusSPS == noErr, statusPPS == noErr, let spsPointer = spsPointer, let ppsPointer = ppsPointer {
                            // 更新参数集缓存
                            let sps = Data(bytes: spsPointer, count: spsSize)
                            let pps = Data(bytes: ppsPointer, count: ppsSize)

                            // 检查是否是第一次提取（为nil）或参数集内容有变化
                            let firstTime = pusher.lastSPS == nil || pusher.lastPPS == nil
                            let changed = (pusher.lastSPS != sps || pusher.lastPPS != pps)

                            if firstTime || changed {
                                pusher.lastSPS = sps
                                pusher.lastPPS = pps
                                pusher.paramsExtracted = true

                                let extra = firstTime ? "（首次提取）" : "（参数集已更新）"
                                print("编码端提取H.264参数集成功: SPS=\(spsSize)B, PPS=\(ppsSize)B\(extra) (isKeyframe=\(isKeyframe))")

                                // 立即发送参数集到拉流端
                                pusher.sendParameterSetsIfAvailable()
                            }
                        }
                    } else {
                        // H.265参数集提取（VPS/SPS/PPS）
                        var vpsPointer: UnsafePointer<UInt8>?
                        var vpsSize: Int = 0
                        var spsPointer: UnsafePointer<UInt8>?
                        var spsSize: Int = 0
                        var ppsPointer: UnsafePointer<UInt8>?
                        var ppsSize: Int = 0
                        var parameterSetCount: Int = 0
                        
                        let statusVPS = CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(formatDesc, parameterSetIndex: 0, parameterSetPointerOut: &vpsPointer, parameterSetSizeOut: &vpsSize, parameterSetCountOut: &parameterSetCount, nalUnitHeaderLengthOut: nil)
                        let statusSPS = CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(formatDesc, parameterSetIndex: 1, parameterSetPointerOut: &spsPointer, parameterSetSizeOut: &spsSize, parameterSetCountOut: &parameterSetCount, nalUnitHeaderLengthOut: nil)
                        let statusPPS = CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(formatDesc, parameterSetIndex: 2, parameterSetPointerOut: &ppsPointer, parameterSetSizeOut: &ppsSize, parameterSetCountOut: &parameterSetCount, nalUnitHeaderLengthOut: nil)
                        
                        if statusVPS == noErr, statusSPS == noErr, statusPPS == noErr,
                           let vpsPointer = vpsPointer, let spsPointer = spsPointer, let ppsPointer = ppsPointer {
                            // 更新参数集缓存
                            let vps = Data(bytes: vpsPointer, count: vpsSize)
                            let sps = Data(bytes: spsPointer, count: spsSize)
                            let pps = Data(bytes: ppsPointer, count: ppsSize)

                            // 检查是否是第一次提取（为nil）或参数集内容有变化
                            let firstTime = pusher.lastVPS == nil || pusher.lastSPS == nil || pusher.lastPPS == nil
                            let changed = (pusher.lastVPS != vps || pusher.lastSPS != sps || pusher.lastPPS != pps)

                            if firstTime || changed {
                                pusher.lastVPS = vps
                                pusher.lastSPS = sps
                                pusher.lastPPS = pps
                                pusher.paramsExtracted = true

                                let extra = firstTime ? "（首次提取）" : "（参数集已更新）"
                                print("编码端提取H.265参数集成功: VPS=\(vpsSize)B, SPS=\(spsSize)B, PPS=\(ppsSize)B\(extra) (isKeyframe=\(isKeyframe))")

                                // 立即发送参数集到拉流端
                                pusher.sendParameterSetsIfAvailable()
                            }
                        }
                    }
                }
                
                // 获取编码后的视频数据
                if let dataBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) {
                    var blockBufferLength: Int = 0
                    var blockBufferPointer: UnsafeMutablePointer<Int8>?
                    
                    // 获取CMBlockBuffer的数据指针和长度
                    let status = CMBlockBufferGetDataPointer(dataBuffer, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &blockBufferLength, dataPointerOut: &blockBufferPointer)
                    
                    if status == kCMBlockBufferNoErr, let blockBufferPointer = blockBufferPointer {
                        // 创建Data对象
                        var data = Data(bytes: blockBufferPointer, count: blockBufferLength)
                        
                        if pusher.codecType == .h264 {
                            // H.264: 如该帧包含IDR(5)，确保在该帧前置SPS/PPS
                            let nalTypes = VideoPusher.parseNalTypes(from: data, codecType: .h264)
                            print("编码端本帧H.264 NAL类型: \(nalTypes)")
                            if nalTypes.contains(5), let sps = pusher.lastSPS, let pps = pusher.lastPPS {
                                var combined = Data()
                                var spsLenBE = withUnsafeBytes(of: UInt32(sps.count).bigEndian, Array.init)
                                var ppsLenBE = withUnsafeBytes(of: UInt32(pps.count).bigEndian, Array.init)
                                combined.append(Data(bytes: &spsLenBE, count: 4))
                                combined.append(sps)
                                combined.append(Data(bytes: &ppsLenBE, count: 4))
                                combined.append(pps)
                                combined.append(data)
                                data = combined
                                print("IDR帧已前置参数集：SPS(\(sps.count)) PPS(\(pps.count))")
                            }
                        } else {
                            // H.265: 如该帧包含IDR(19)，确保在该帧前置VPS/SPS/PPS
                            let nalTypes = VideoPusher.parseNalTypes(from: data, codecType: .h265)
                            print("编码端本帧H.265 NAL类型: \(nalTypes)")
                            if nalTypes.contains(19), let vps = pusher.lastVPS, let sps = pusher.lastSPS, let pps = pusher.lastPPS {
                                var combined = Data()
                                var vpsLenBE = withUnsafeBytes(of: UInt32(vps.count).bigEndian, Array.init)
                                var spsLenBE = withUnsafeBytes(of: UInt32(sps.count).bigEndian, Array.init)
                                var ppsLenBE = withUnsafeBytes(of: UInt32(pps.count).bigEndian, Array.init)
                                combined.append(Data(bytes: &vpsLenBE, count: 4))
                                combined.append(vps)
                                combined.append(Data(bytes: &spsLenBE, count: 4))
                                combined.append(sps)
                                combined.append(Data(bytes: &ppsLenBE, count: 4))
                                combined.append(pps)
                                combined.append(data)
                                data = combined
                                print("IDR帧已前置参数集：VPS(\(vps.count)) SPS(\(sps.count)) PPS(\(pps.count))")
                            }
                        }
                        
                        // 检查并打印数据前缀
                        if data.count > 4 {
                            let prefix = data.prefix(16)
                            let codecName = pusher.codecType == .h264 ? "H.264" : "H.265"
                            print("编码后\(codecName)数据前缀: \(prefix.map { String(format: "%02X", $0) }.joined(separator: ", "))")
                        }
                        
                        // 推流
                        pusher.pushStream(data)
                    }
                }
            },
            refcon: UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque()),
            compressionSessionOut: &session
        )
        
        if status == noErr, let session = session {
            compressionSession = session
            
            // 设置编码参数
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: codecType.profileLevel)
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: NSNumber(value: 2000000)) // 2Mbps
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: NSNumber(value: 30)) // 30帧一个关键帧
            
            // 准备编码会话
            VTCompressionSessionPrepareToEncodeFrames(session)
            
            let codecName = codecType == .h264 ? "H.264" : "H.265"
            print("编码器初始化成功: \(codecName)")
        } else {
            print("编码器初始化失败: \(status)")
        }
    }
    
    private func setupNetwork() {
        // 从UserDefaults获取配置的IP和端口
        let serverIP = UserDefaults.standard.string(forKey: "server_ip_address") ?? "127.0.0.1"
        let serverPort = UInt16(UserDefaults.standard.string(forKey: "server_port_number") ?? "8090") ?? 8090
        
        // 创建客户端用于推流（连接到配置的服务器）
        let connection = NWConnection(to: .hostPort(host: NWEndpoint.Host(serverIP), port: NWEndpoint.Port(rawValue: serverPort)!), using: .tcp)
        self.connection = connection
        
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready:
                self.connectionReady = true
                let ipAddress = self.getIPAddress()
                print("客户端连接成功，推流IP: \(ipAddress), 推流端口: 8090")

                // 延迟发送参数集，给编码器和摄像头足够时间产生第一帧
                // 摄像头采集 + 编码器产生第一帧 + 提取参数集 需要较长时间
                // 分多次尝试发送参数集，确保能成功
                for delay in [0.05, 0.15, 0.3, 0.5] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                        print("连接就绪\(delay)秒后，尝试发送参数集（第\(Int(delay * 20))次尝试）")
                        self.sendParameterSetsIfAvailable()
                    }
                }

                // 0.6秒后开始发送队列数据
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    print("连接就绪0.6秒后，开始发送队列数据")
                    self.flushSendQueue()
                }
            case .failed(let error):
                print("客户端连接失败: \(error)")
                connection.cancel()
                self.connectionReady = false
            default:
                break
            }
        }
        
        connection.start(queue: networkQueue)
    }
    
    private func flushSendQueue() {
        guard connectionReady, let connection = connection else { return }

        // 先确保发送最新的参数集
        sendParameterSetsIfAvailable()

        // 然后发送队列中的数据
        while !sendQueue.isEmpty {
            let data = sendQueue.removeFirst()
            connection.send(content: data, completion: .contentProcessed { error in
                if let error = error {
                    print("队列发送失败: \(error)")
                } else {
                    print("队列发送成功: \(data.count) bytes")
                }
            })
        }
    }
    
    private func makeParamPayload(sps: Data, pps: Data, vps: Data? = nil) -> Data {
        var payload = Data()
        
        if let vps = vps {
            // H.265: VPS/SPS/PPS
            var vpsLenBE = withUnsafeBytes(of: UInt32(vps.count).bigEndian, Array.init)
            var spsLenBE = withUnsafeBytes(of: UInt32(sps.count).bigEndian, Array.init)
            var ppsLenBE = withUnsafeBytes(of: UInt32(pps.count).bigEndian, Array.init)
            payload.append(Data(bytes: &vpsLenBE, count: 4))
            payload.append(vps)
            payload.append(Data(bytes: &spsLenBE, count: 4))
            payload.append(sps)
            payload.append(Data(bytes: &ppsLenBE, count: 4))
            payload.append(pps)
        } else {
            // H.264: SPS/PPS
            var spsLenBE = withUnsafeBytes(of: UInt32(sps.count).bigEndian, Array.init)
            var ppsLenBE = withUnsafeBytes(of: UInt32(pps.count).bigEndian, Array.init)
            payload.append(Data(bytes: &spsLenBE, count: 4))
            payload.append(sps)
            payload.append(Data(bytes: &ppsLenBE, count: 4))
            payload.append(pps)
        }
        
        return payload
    }
    
    private func sendParameterSetsIfAvailable() {
        let payload: Data?
        let codecName = codecType == .h264 ? "H.264" : "H.265"

        if codecType == .h264 {
            guard let sps = lastSPS, let pps = lastPPS else {
                print("H.264参数集不完整，无法发送")
                return
            }
            payload = makeParamPayload(sps: sps, pps: pps)
        } else {
            guard let vps = lastVPS, let sps = lastSPS, let pps = lastPPS else {
                print("H.265参数集不完整，无法发送")
                return
            }
            payload = makeParamPayload(sps: sps, pps: pps, vps: vps)
        }

        guard let paramPayload = payload else { return }

        // 外层帧长
        var lenBE = withUnsafeBytes(of: UInt32(paramPayload.count).bigEndian, Array.init)
        let framed = Data(bytes: &lenBE, count: 4) + paramPayload

        if connectionReady, let connection = connection {
            // 连接就绪，直接发送
            connection.send(content: framed, completion: .contentProcessed { error in
                if let error = error {
                    print("\(codecName)参数集发送失败: \(error)")
                } else {
                    print("\(codecName)参数集发送成功: \(paramPayload.count) bytes (外层帧共\(framed.count) bytes)")
                }
            })
        } else {
            // 连接未就绪，加入队列等待
            sendQueue.append(framed)
            print("连接未就绪，\(codecName)参数集已入队: payload=\(paramPayload.count)B, framed=\(framed.count)B, 队列=\(sendQueue.count)")
        }
        paramsPendingToSend = false
    }
    
    private func getIPAddress() -> String {
        var address = "localhost"
        
        // 尝试获取设备的实际IP地址
        if let interfaces = CNCopySupportedInterfaces() as NSArray? {
            for interface in interfaces {
                if let interfaceName = interface as? String {
                    if let networkInfo = CNCopyCurrentNetworkInfo(interfaceName as CFString) as NSDictionary? {
                        if let ip = networkInfo["IPv4"] as? String {
                            address = ip
                            break
                        }
                    }
                }
            }
        }
        
        return address
    }
    
    private func pushStream(_ data: Data) {
        // 实现推流逻辑
        print("推流数据大小: \(data.count) bytes")
        
        // 帧边界：在每帧前添加4字节大端长度前缀
        var lengthPrefix = withUnsafeBytes(of: UInt32(data.count).bigEndian, Array.init)
        let framed = Data(bytes: &lengthPrefix, count: 4) + data
        
        // 通过网络发送数据（包含长度前缀）
        if connectionReady, let connection = connection {
            connection.send(content: framed, completion: .contentProcessed { error in
                if let error = error {
                    print("推流失败: \(error)")
                } else {
                    print("推流成功")
                }
            })
        } else {
            // 连接未就绪，入队等待ready后发送
            print("连接未就绪，入队本帧")
            sendQueue.append(framed)
            print("当前发送队列长度: \(sendQueue.count)")
        }
    }
    
    // MARK: - AVCaptureVideoDataOutputSampleBufferDelegate
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        // 处理采集到的视频数据
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer), let session = compressionSession else { return }

        // 首次采集时打印日志
        if lastSPS == nil && lastPPS == nil && lastVPS == nil {
            print("摄像头首次采集到视频帧，开始编码")
        }

        let presentationTimeStamp = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)

        // 编码视频帧
        var flags: VTEncodeInfoFlags = []
        let status = VTCompressionSessionEncodeFrame(
            session,
            imageBuffer: pixelBuffer,
            presentationTimeStamp: presentationTimeStamp,
            duration: CMTime.invalid,
            frameProperties: nil,
            sourceFrameRefcon: nil,
            infoFlagsOut: &flags
        )

        if status != noErr {
            print("编码失败: \(status)")
        }
    }
    
    func stop() {
        print("开始停止推流器")

        // 先取消连接，防止新数据发送
        connection?.cancel()
        connectionReady = false
        connection = nil

        // 停止采集并清理视频输出
        captureSession?.stopRunning()

        // 移除视频输出
        if let output = videoOutput {
            captureSession?.removeOutput(output)
            videoOutput = nil
            print("已移除视频输出")
        }

        // 完成并失效编码会话
        if let session = compressionSession {
            VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: CMTime.invalid)
            VTCompressionSessionInvalidate(session)
            compressionSession = nil
        }

        // 清空发送队列
        if !sendQueue.isEmpty {
            print("停止推拉流，清空发送队列：\(sendQueue.count) 帧数据")
            sendQueue.removeAll()
        }

        // 清空参数集
        lastSPS = nil
        lastPPS = nil
        lastVPS = nil
        paramsPendingToSend = false
        paramsExtracted = false

        print("推流器已完全停止，所有资源已释放")
    }
    
    // 解析AVCC（4字节长度前缀）格式中的 NAL 单元类型集合
    private static func parseNalTypes(from data: Data, codecType: VideoCodecType = .h264) -> [UInt8] {
        var types: [UInt8] = []
        var index = 0
        while index + 4 <= data.count {
            let length = Int(data[index]) << 24 | Int(data[index + 1]) << 16 | Int(data[index + 2]) << 8 | Int(data[index + 3])
            if length <= 0 || index + 4 + length > data.count { break }
            let nalStart = index + 4
            let nalType: UInt8
            
            if codecType == .h264 {
                // H.264: NAL类型在低5位
                nalType = data[nalStart] & 0x1F
            } else {
                // H.265: NAL类型在高6位（忽略forbidden_zero_bit）
                nalType = (data[nalStart] & 0x7E) >> 1
            }
            
            types.append(nalType)
            index = nalStart + length
        }
        return types
    }
}
