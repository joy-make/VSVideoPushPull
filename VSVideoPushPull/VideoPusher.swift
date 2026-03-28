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
    
    /// 标记是否有待发送的参数集
    private var paramsPendingToSend = false
    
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
    
    private func setupPreviewLayer() {
        captureQueue.sync {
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
    }
    
    func start() {
        // 在后台线程启动捕获会话
        captureQueue.async {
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
        
        do {
            // 创建视频输出
            videoOutput = AVCaptureVideoDataOutput()
            videoOutput?.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)]
            videoOutput?.alwaysDiscardsLateVideoFrames = true
            
            // 设置视频数据输出的代理
            videoOutput?.setSampleBufferDelegate(self, queue: captureQueue)
            
            // 添加视频输出
            if captureSession.canAddOutput(videoOutput!) {
                captureSession.addOutput(videoOutput!)
            }
            
            // 开始采集
            captureSession.startRunning()
            
        } catch {
            print("视频采集初始化失败: \(error)")
        }
    }
    
    private func setupEncoder() {
        // 实现H265编码器
        let width = 1280
        let height = 720
        
        var session: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(width),
            height: Int32(height),
            codecType: kCMVideoCodecType_H264,
            encoderSpecification: nil,
            imageBufferAttributes: nil,
            compressedDataAllocator: kCFAllocatorDefault,
            outputCallback: { (outputCallbackRefCon, sourceFrameRefCon, status, infoFlags, sampleBuffer) in
                guard let sampleBuffer = sampleBuffer else { return }
                let pusher = Unmanaged<VideoPusher>.fromOpaque(outputCallbackRefCon!).takeUnretainedValue()
                
                // 判定是否关键帧，并提取/缓存SPS/PPS
                var isKeyframe = false
                if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[CFString: Any]],
                   let first = attachments.first {
                    isKeyframe = (first[kCMSampleAttachmentKey_NotSync] as? Bool) == false
                }
                if let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer) {
                    var spsPointer: UnsafePointer<UInt8>?
                    var spsSize: Int = 0
                    var ppsPointer: UnsafePointer<UInt8>?
                    var ppsSize: Int = 0
                    var parameterSetCount: Int = 0
                    
                    let statusSPS = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(formatDesc, parameterSetIndex: 0, parameterSetPointerOut: &spsPointer, parameterSetSizeOut: &spsSize, parameterSetCountOut: &parameterSetCount, nalUnitHeaderLengthOut: nil)
                    let statusPPS = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(formatDesc, parameterSetIndex: 1, parameterSetPointerOut: &ppsPointer, parameterSetSizeOut: &ppsSize, parameterSetCountOut: &parameterSetCount, nalUnitHeaderLengthOut: nil)
                    
                    if statusSPS == noErr, statusPPS == noErr, let spsPointer = spsPointer, let ppsPointer = ppsPointer {
                        if pusher.lastSPS == nil || pusher.lastPPS == nil {
                            pusher.lastSPS = Data(bytes: spsPointer, count: spsSize)
                            pusher.lastPPS = Data(bytes: ppsPointer, count: ppsSize)
                            print("编码端提取SPS/PPS成功: SPS=\(spsSize)B, PPS=\(ppsSize)B（isKeyframe=\(isKeyframe)）")
                        }
                    } else {
                        if pusher.lastSPS == nil || pusher.lastPPS == nil {
                            print("编码端提取SPS/PPS失败: statusSPS=\(statusSPS), statusPPS=\(statusPPS)，isKeyframe=\(isKeyframe)")
                        }
                    }
                }
                
                // 获取编码后的H264数据
                if let dataBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) {
                    var blockBufferLength: Int = 0
                    var blockBufferPointer: UnsafeMutablePointer<Int8>?
                    
                    // 获取CMBlockBuffer的数据指针和长度
                    let status = CMBlockBufferGetDataPointer(dataBuffer, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &blockBufferLength, dataPointerOut: &blockBufferPointer)
                    
                    if status == kCMBlockBufferNoErr, let blockBufferPointer = blockBufferPointer {
                        // 创建Data对象
                        var data = Data(bytes: blockBufferPointer, count: blockBufferLength)
                        
                        // 如该帧包含IDR(5)，确保在该帧前置SPS/PPS，并打印NAL类型
                        let nalTypes = VideoPusher.parseNalTypes(from: data)
                        print("编码端本帧NAL类型: \(nalTypes)")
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
                        
                        // 检查是否包含H.264 NAL单元
                        if data.count > 4 {
                            // 打印数据的前16个字节，以便查看数据格式
                            let prefix = data.prefix(16)
                            print("编码后数据前缀: \(prefix.map { String(format: "%02X", $0) }.joined(separator: ", "))")
                        }
                        
                        // 注意：上方已在检测到IDR时前置参数集，这里不再重复前置，避免重复叠加
                        
                        // 在这里实现推流逻辑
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
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_Baseline_AutoLevel)
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: NSNumber(value: 2000000)) // 2Mbps
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: NSNumber(value: 30)) // 30帧一个关键帧
            
            // 准备编码会话
            VTCompressionSessionPrepareToEncodeFrames(session)
        } else {
            print("编码器初始化失败: \(status)")
        }
    }
    
    private func setupNetwork() {
        // 创建客户端用于推流（连接到本地）
        let connection = NWConnection(to: .hostPort(host: "127.0.0.1", port: 8090), using: .tcp)
        self.connection = connection
        
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready:
                self.connectionReady = true
                let ipAddress = self.getIPAddress()
                print("客户端连接成功，推流IP: \(ipAddress), 推流端口: 8090")
                // 优先下发最新参数集
                self.sendParameterSetsIfAvailable()
                // 发送积压队列
                self.flushSendQueue()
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
    
    private func makeParamPayload(sps: Data, pps: Data) -> Data {
        var payload = Data()
        var spsLenBE = withUnsafeBytes(of: UInt32(sps.count).bigEndian, Array.init)
        var ppsLenBE = withUnsafeBytes(of: UInt32(pps.count).bigEndian, Array.init)
        payload.append(Data(bytes: &spsLenBE, count: 4))
        payload.append(sps)
        payload.append(Data(bytes: &ppsLenBE, count: 4))
        payload.append(pps)
        return payload
    }
    
    private func sendParameterSetsIfAvailable() {
        guard let sps = lastSPS, let pps = lastPPS else { return }
        let payload = makeParamPayload(sps: sps, pps: pps)
        // 外层帧长
        var lenBE = withUnsafeBytes(of: UInt32(payload.count).bigEndian, Array.init)
        let framed = Data(bytes: &lenBE, count: 4) + payload
        if connectionReady, let connection = connection {
            connection.send(content: framed, completion: .contentProcessed { error in
                if let error = error {
                    print("参数集发送失败: \(error)")
                } else {
                    print("参数集发送成功: \(payload.count) bytes (外层帧共\(framed.count) bytes)")
                }
            })
        } else {
            sendQueue.append(framed)
            print("连接未就绪，参数集已入队: payload=\(payload.count)B, framed=\(framed.count)B, 队列=\(sendQueue.count)")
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
        captureSession?.stopRunning()
        if let session = compressionSession {
            VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: CMTime.invalid)
            VTCompressionSessionInvalidate(session)
        }
        connection?.cancel()
        connectionReady = false
    }
    
    // 解析AVCC（4字节长度前缀）格式中的 NAL 单元类型集合
    private static func parseNalTypes(from data: Data) -> [UInt8] {
        var types: [UInt8] = []
        var index = 0
        while index + 4 <= data.count {
            let length = Int(data[index]) << 24 | Int(data[index + 1]) << 16 | Int(data[index + 2]) << 8 | Int(data[index + 3])
            if length <= 0 || index + 4 + length > data.count { break }
            let nalStart = index + 4
            let nalType = data[nalStart] & 0x1F
            types.append(nalType)
            index = nalStart + length
        }
        return types
    }
}
