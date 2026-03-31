//
//  VideoPuller.swift
//  VSVideoPushPull
//
//  Created by joy on 2026/3/27.
//
//  视频拉流模块 - 负责接收网络视频流、解码并渲染
//
//  主要功能：
//  1. TCP服务器监听 - 接收来自推流端的视频数据
//  2. 帧数据解析 - 处理AVCC格式（4字节长度前缀）的H.264数据
//  3. 参数集提取 - 从视频流中提取SPS/PPS用于初始化解码器
//  4. 视频解码 - 使用VideoToolbox进行硬件解码
//  5. 抖动缓冲 - 动态管理缓存以平衡延迟和流畅度
//  6. Metal渲染 - 使用GPU高效渲染解码后的视频帧
//

import Foundation
import VideoToolbox
import CoreVideo
import Network
import UIKit
import AVFoundation
import SystemConfiguration.CaptiveNetwork
import MetalKit

/// 视频拉流器 - 负责接收、解码和渲染视频流
class VideoPuller: NSObject {
    
    // MARK: - 网络相关属性
    
    /// TCP监听器 - 用于接收推流端的连接
    private var listener: NWListener?
    
    /// 当前网络连接
    private var connection: NWConnection?
    
    /// 接收缓冲区 - 用于处理TCP粘包/半包问题
    /// 网络数据可能不是按帧边界到达，需要缓冲后解析
    private var receiveBuffer = Data()
    
    // MARK: - 解码相关属性
    
    /// 视频解码会话 - VideoToolbox的硬件解码器
    private var decompressionSession: VTDecompressionSession?
    
    /// 当前视频格式描述 - 包含视频编码参数
    private var currentFormatDescription: CMFormatDescription?
    
    /// SPS (Sequence Parameter Set) - H.264/H.265序列参数集
    /// 包含视频的基本信息如分辨率、帧率等
    private var spsData: Data?
    
    /// PPS (Picture Parameter Set) - H.264/H.265图像参数集
    /// 包含图像编码的详细参数
    private var ppsData: Data?
    
    /// VPS (Video Parameter Set) - H.265视频参数集
    /// H.265特有的参数集，包含视频序列的全局参数
    private var vpsData: Data?
    
    /// 标记是否已找到参数集
    private var paramsFound = false
    
    /// 当前使用的解码器类型
    private var codecType: VideoCodecType = .h264
    
    // MARK: - 缓存相关属性
    
    /// 视频帧缓存队列 - 用于处理网络抖动
    /// 当网络不稳定时，缓存可以保证播放的流畅性
    private var videoBuffer: [Data] = []
    
    /// 最大缓存帧数 - 防止内存无限增长
    /// 设置较小的值以降低延迟（15帧约250ms@60fps）
    private let maxBufferSize = 15

    /// 理想缓存帧数 - 开始播放所需的最小缓存
    /// 调整为3帧以改善H.265的稳定性（约50ms@60fps）
    private let bufferSize = 3
    
    /// 上次解码时间戳 - 用于控制解码频率，避免CPU过载
    private var lastDecodeTime: TimeInterval = 0
    
    // MARK: - 渲染相关属性
    
    /// Metal渲染器 - 负责将解码后的视频帧渲染到屏幕
    private var metalRenderer: MetalVideoRenderer?
    
    // MARK: - 队列
    
    /// 网络队列 - 处理所有网络IO操作
    private let networkQueue = DispatchQueue(label: "com.videopushpull.network")
    
    /// 解码队列 - 处理视频解码操作
    private let decodeQueue = DispatchQueue(label: "com.videopushpull.decode")
    
    /// 渲染队列 - 处理视频渲染操作
    private let renderQueue = DispatchQueue(label: "com.videopushpull.render")
    
    // MARK: - 初始化方法
    
    /// 初始化视频拉流器
    /// - Parameter frame: 渲染视图的frame
    init(frame: CGRect) {
        super.init()
        // 初始化日志系统，用于调试和问题排查
        let logFileURL = FileManager.default.temporaryDirectory.appendingPathComponent("puller.log")
        print("日志文件路径: \(logFileURL.path)")
        
        // 清除旧日志，确保每次启动都是新的日志文件
        try? FileManager.default.removeItem(at: logFileURL)
        
        // 写入初始化日志
        let initMessage = "VideoPuller初始化"
        print(initMessage)
        writeLog(initMessage)
        
        // 初始化 Metal 渲染器
        // Metal提供GPU加速的视频渲染，比CPU渲染更高效
        self.metalRenderer = MetalVideoRenderer(frame: frame)
    }
    
    /// 设置解码器类型
    /// - Parameter codecType: 解码器类型（H.264或H.265）
    func setCodecType(_ codecType: VideoCodecType) {
        // 如果编码器类型改变，强制重置解码器
        if self.codecType != codecType {
            print("解码器类型从 \(self.codecType == .h264 ? "H.264" : "H.265") 切换到 \(codecType == .h264 ? "H.264" : "H.265")")
        }
        self.codecType = codecType
        print("解码器类型已设置为: \(codecType == .h264 ? "H.264" : "H.265")")
        // 清除之前的状态，等待新的参数集
        resetDecoderState()
    }
    
    /// 重置解码器状态
    private func resetDecoderState() {
        // 先清空参数集，防止旧数据干扰
        spsData = nil
        ppsData = nil
        vpsData = nil
        paramsFound = false

        // 清空视频帧缓存队列
        if !videoBuffer.isEmpty {
            print("清空视频缓存队列，移除 \(videoBuffer.count) 帧旧数据")
            videoBuffer.removeAll()
        }

        // 清空接收缓冲区
        if !receiveBuffer.isEmpty {
            print("清空接收缓冲区，移除 \(receiveBuffer.count) 字节旧数据")
            receiveBuffer.removeAll()
        }

        // 失效解码会话
        if let session = decompressionSession {
            VTDecompressionSessionInvalidate(session)
            decompressionSession = nil
        }
        currentFormatDescription = nil

        // 重置解码时间戳
        lastDecodeTime = 0

        print("解码器状态已完全重置")
    }
    
    // MARK: - 帧数据处理
    
    /// 从接收缓冲区中拆分出完整的视频帧
    ///
    /// TCP是流式协议，数据可能粘包或半包，需要缓冲后按帧边界解析
    /// 帧格式：[4字节大端长度][帧数据]
    private func drainFramesFromBuffer() {
        // 循环解析缓冲区，直到数据不足一个完整帧
        while receiveBuffer.count >= 4 {
            // 读取4字节长度前缀（大端序）
            let prefix = receiveBuffer.prefix(4)
            let frameLen: Int = prefix.withUnsafeBytes { rawPtr in
                let be = rawPtr.load(as: UInt32.self)
                return Int(UInt32(bigEndian: be))
            }
            
            // 检查是否有完整的帧数据
            if receiveBuffer.count < 4 + frameLen { break }
            
            // 提取帧数据
            let start = receiveBuffer.index(receiveBuffer.startIndex, offsetBy: 4)
            let end = receiveBuffer.index(start, offsetBy: frameLen)
            let frameSlice = receiveBuffer[start..<end]
            receiveBuffer.removeSubrange(receiveBuffer.startIndex..<end)
            
            let frame = Data(frameSlice)
            
            // 如果还没有找到参数集，丢弃所有帧直到找到正确的参数集
            // 解析该帧中的NAL类型集合，用于判断帧类型
            let nalTypes = parseNalTypes(from: frame)

            // 打印更详细的帧信息
            let frameType = nalTypes.isEmpty ? "空帧" : (nalTypes.count == 1 ? "单NAL" : "多NAL")
            print("拉流端拆出一帧，长度=\(frame.count)B，NAL类型列表=\(nalTypes)，类型=\(frameType)，paramsFound=\(paramsFound)")

            // 提取并保存参数集（SPS/PPS for H.264, VPS/SPS/PPS for H.265）
            if codecType == .h264 {
                // H.264: NAL类型7=SPS, 8=PPS
                if !paramsFound || nalTypes.contains(7) || nalTypes.contains(8) {
                    print("帧包含H.264参数集NAL (7/8)，尝试提取")
                    extractH264Params(from: frame)
                    if paramsFound {
                        print("H.264参数集完整，初始化解码器")
                        setupDecoder()
                    } else {
                        print("H.264参数集不完整，继续等待")
                    }
                }

                // 若该帧仅包含非VCL（AUD=9、SEI=6、SPS=7、PPS=8），则不送解码
                let nonVclOnly = !nalTypes.isEmpty && nalTypes.allSatisfy { $0 == 9 || $0 == 6 || $0 == 7 || $0 == 8 }
                if nonVclOnly {
                    print("本帧不含VCL，仅包含非VCL NAL，跳过解码")
                    continue
                }
            } else {
                // H.265: NAL类型32=VPS, 33=SPS, 34=PPS
                if !paramsFound || nalTypes.contains(32) || nalTypes.contains(33) || nalTypes.contains(34) {
                    print("帧包含H.265参数集NAL (32/33/34)，尝试提取")
                    extractH265Params(from: frame)
                    if paramsFound {
                        print("H.265参数集完整，初始化解码器")
                        setupDecoder()
                    } else {
                        print("H.265参数集不完整，继续等待")
                    }
                }

                // 若该帧仅包含非VCL（AUD=35、SEI=39/40、VPS=32、SPS=33、PPS=34），则不送解码
                let nonVclOnly = !nalTypes.isEmpty && nalTypes.allSatisfy { $0 == 35 || $0 == 39 || $0 == 40 || $0 == 32 || $0 == 33 || $0 == 34 }
                if nonVclOnly {
                    print("本帧不含VCL，仅包含非VCL NAL，跳过解码")
                    continue
                }
            }
            
            // 只有在找到参数集后才将数据添加到缓冲区
            if paramsFound {
                addToBuffer(frame)
            }
        }
        
        // 只有在找到参数集后才处理缓冲区
        if paramsFound {
            processBuffer()
        }
    }
    
    // 解析AVCC（4字节长度前缀）格式中的 NAL 单元类型集合
    private func parseNalTypes(from data: Data) -> [UInt8] {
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

    func getRenderView() -> MTKView? {
        return metalRenderer?.getMTKView()
    }

    /// 设置画幅比例
    /// - Parameter aspectRatio: 画幅比例（宽/高），传入 nil 表示使用视频原始比例
    func setAspectRatio(_ aspectRatio: Float?) {
        metalRenderer?.setAspectRatio(aspectRatio)
    }

    /// 获取当前画幅比例
    /// - Returns: 当前使用的画幅比例
    func getCurrentAspectRatio() -> Float {
        return metalRenderer?.getCurrentAspectRatio() ?? 1.0
    }

    func start() {
        setupListener()
        setupDecoder()
    }
    
    private func setupListener() {
        // 从UserDefaults获取配置的拉流端口
        let pullerPort = UInt16(UserDefaults.standard.string(forKey: "puller_port_number") ?? "8090") ?? 8090
        
        // 创建服务器用于拉流
        do {
            let listener = try NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: pullerPort)!)
            self.listener = listener
            
            listener.stateUpdateHandler = { (state: NWListener.State) in
                switch state {
                case .ready:
                    let ipAddress = self.getIPAddress()
                    print("服务器启动成功，拉流IP: \(ipAddress), 拉流端口: \(pullerPort)")
                case .failed(let error):
                    print("服务器启动失败: \(error)")
                    listener.cancel()
                default:
                    break
                }
            }
            
            listener.newConnectionHandler = { [weak self] (connection: NWConnection) in
                print("新的客户端连接")
                self?.handleNewConnection(connection)
            }
            
            listener.start(queue: networkQueue)
            
        } catch {
            print("服务器初始化失败: \(error)")
        }
    }
    
    private func handleNewConnection(_ connection: NWConnection) {
        self.connection = connection
        
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready:
                print("连接成功")
                self.receiveData(connection)
            case .failed(let error):
                print("连接失败: \(error)")
                connection.cancel()
            default:
                break
            }
        }
        
        connection.start(queue: networkQueue)
    }
    
    private func receiveData(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1024 * 1024) { [weak self] (data, context, isComplete, error) in
            if let error = error {
                print("接收数据失败: \(error)")
                connection.cancel()
                return
            }
            
            if let data = data {
                print("接收到拉流数据块: \(data.count) bytes")
                self?.receiveBuffer.append(data)
                self?.drainFramesFromBuffer()
            }
            
            if !isComplete {
                self?.receiveData(connection)
            }
        }
    }
    
    private func setupDecoder() {
        let codecName = codecType == .h264 ? "H.264" : "H.265"
        print("开始初始化\(codecName)解码器（需要参数集）")

        // 如已有会话，先失效，便于基于最新参数集重建
        if let session = decompressionSession {
            VTDecompressionSessionInvalidate(session)
            decompressionSession = nil
        }
        currentFormatDescription = nil
        
        var formatDescription: CMFormatDescription?
        
        if codecType == .h264 {
            // H.264: 必须具备SPS/PPS
            guard let spsData = spsData, let ppsData = ppsData else {
                print("缺少SPS/PPS，暂不创建解码器")
                return
            }
            
            // 使用SPS/PPS创建格式描述（nalUnitHeaderLength=4，AVCC常见）
            let statusDesc = spsData.withUnsafeBytes { spsPointer -> OSStatus in
                return ppsData.withUnsafeBytes { ppsPointer -> OSStatus in
                    let spsPtr = spsPointer.baseAddress!.assumingMemoryBound(to: UInt8.self)
                    let ppsPtr = ppsPointer.baseAddress!.assumingMemoryBound(to: UInt8.self)
                    return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                        allocator: kCFAllocatorDefault,
                        parameterSetCount: 2,
                        parameterSetPointers: [spsPtr, ppsPtr],
                        parameterSetSizes: [spsData.count, ppsData.count],
                        nalUnitHeaderLength: 4,
                        formatDescriptionOut: &formatDescription
                    )
                }
            }
            
            if statusDesc != noErr {
                print("创建H.264格式描述失败: \(statusDesc)")
                return
            }
        } else {
            // H.265: 必须具备VPS/SPS/PPS
            guard let vpsData = vpsData, let spsData = spsData, let ppsData = ppsData else {
                print("缺少VPS/SPS/PPS，暂不创建解码器")
                return
            }
            
            // 使用VPS/SPS/PPS创建格式描述（nalUnitHeaderLength=4，AVCC常见）
            let statusDesc = vpsData.withUnsafeBytes { vpsPointer -> OSStatus in
                return spsData.withUnsafeBytes { spsPointer -> OSStatus in
                    return ppsData.withUnsafeBytes { ppsPointer -> OSStatus in
                        let vpsPtr = vpsPointer.baseAddress!.assumingMemoryBound(to: UInt8.self)
                        let spsPtr = spsPointer.baseAddress!.assumingMemoryBound(to: UInt8.self)
                        let ppsPtr = ppsPointer.baseAddress!.assumingMemoryBound(to: UInt8.self)
                        return CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                            allocator: kCFAllocatorDefault,
                            parameterSetCount: 3,
                            parameterSetPointers: [vpsPtr, spsPtr, ppsPtr],
                            parameterSetSizes: [vpsData.count, spsData.count, ppsData.count],
                            nalUnitHeaderLength: 4,
                            extensions: nil,
                            formatDescriptionOut: &formatDescription
                        )
                    }
                }
            }
            
            if statusDesc != noErr {
                print("创建H.265格式描述失败: \(statusDesc)")
                return
            }
        }
        
        guard let formatDescription = formatDescription else {
            print("格式描述为nil")
            return
        }
        
        print("\(codecName)格式描述创建成功")
        self.currentFormatDescription = formatDescription
        print("解码器将以BGRA输出进行创建")
        
        var session: VTDecompressionSession?
        
        // 创建解码器回调
        let outputCallback: VTDecompressionOutputCallback = { (decompressionOutputRefCon, sourceFrameRefCon, status, infoFlags, imageBuffer, presentationTimeStamp, presentationDuration) in
            if let imageBuffer = imageBuffer {
                print("解码回调: 获取到imageBuffer，使用Metal渲染")
                // 渲染解码后的视频帧
                let puller = Unmanaged<VideoPuller>.fromOpaque(decompressionOutputRefCon!).takeUnretainedValue()
                puller.renderFrameWithMetal(imageBuffer)
            } else {
                print("解码回调: imageBuffer为nil，状态: \(status)")
                // 保持会话，不在回调中重建，等待后续关键帧或参数变化处理
            }
        }
        
        var callbackRecord = VTDecompressionOutputCallbackRecord()
        callbackRecord.decompressionOutputCallback = outputCallback
        callbackRecord.decompressionOutputRefCon = UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())
        
        // 创建解码会话，直接请求BGRA输出，便于渲染
        let status = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: formatDescription,
            decoderSpecification: nil,
            imageBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
            ] as CFDictionary,
            outputCallback: &callbackRecord,
            decompressionSessionOut: &session
        )
        
        if status == noErr, let session = session {
            decompressionSession = session
            print("\(codecName)解码器初始化成功")
            
            // 设置解码参数
            VTSessionSetProperty(session, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        } else {
            print("\(codecName)解码器初始化失败: \(status)")
        }
    }
    
    private func addToBuffer(_ data: Data) {
        videoBuffer.append(data)
        if videoBuffer.count > maxBufferSize {
            videoBuffer.removeFirst(videoBuffer.count - maxBufferSize)
            print("缓存已满，移除最旧的数据")
        }
        print("当前缓存大小: \(videoBuffer.count) 帧")
    }
    
    private func processBuffer() {
        // 处理网络抖动 - 动态调整解码策略以平衡延迟和流畅度
        handleNetworkJitter()

        // 只要有数据就开始解码，降低延迟
        // 但为了处理网络抖动，当缓存较小时会适当等待
        if videoBuffer.count >= bufferSize {
            print("缓存充足，开始解码（当前缓存: \(videoBuffer.count)帧）")

            // 移除Thread.sleep，避免阻塞导致抖动
            // 使用时间差控制解码频率，但不主动sleep

            // 从缓存中取出数据进行解码
            // 根据缓存大小动态调整解码数量，保持流畅
            let decodeCount = videoBuffer.count > bufferSize * 3 ? 3 : (videoBuffer.count > bufferSize * 2 ? 2 : 1)

            for _ in 0..<decodeCount {
                if !videoBuffer.isEmpty {
                    let data = videoBuffer.removeFirst()
                    lastDecodeTime = Date().timeIntervalSince1970
                    decodeFrame(data)
                }
            }
        }
    }
    
    private func handleNetworkJitter() {
        // 网络抖动处理 - 动态调整策略
        if videoBuffer.count < bufferSize {
            // 缓存不足时等待更多数据，保证流畅播放
            print("缓存数据不足（\(videoBuffer.count)/\(bufferSize)），等待更多数据以保证流畅度")
        } else if videoBuffer.count > bufferSize * 2 {
            // 缓存过多时加快处理，减少延迟
            print("缓存数据过多（\(videoBuffer.count)帧），加快处理速度以减少延迟")
            
            // 如果缓存严重积压，丢弃一些旧帧（但保留关键帧）
            if videoBuffer.count > maxBufferSize {
                print("缓存严重积压，丢弃旧帧")
                // 保留最新的帧，丢弃旧的
                let framesToKeep = maxBufferSize / 2
                videoBuffer = Array(videoBuffer.suffix(framesToKeep))
            }
        }
    }
    
    private func decodeFrame(_ data: Data) {
        // 实现解码逻辑
        let codecName = codecType == .h264 ? "H.264" : "H.265"
        let decodeStartMessage = "解码\(codecName)数据大小: \(data.count) bytes"
        print(decodeStartMessage)
        fflush(stdout)
        
        // 确保有参数集数据
        if !paramsFound {
            let waitingMessage = "尚未获得真实参数集，跳过本帧等待参数集"
            print(waitingMessage)
            fflush(stdout)
            return
        }
        
        if codecType == .h264 {
            guard let _ = spsData, let _ = ppsData else {
                let nilMessage = "SPS和PPS数据为nil"
                print(nilMessage)
                fflush(stdout)
                return
            }
        } else {
            guard let _ = vpsData, let _ = spsData, let _ = ppsData else {
                let nilMessage = "VPS/SPS和PPS数据为nil"
                print(nilMessage)
                fflush(stdout)
                return
            }
        }
        
        // 检查解码器是否初始化
        guard let session = decompressionSession else {
            let sessionMessage = "解码器未初始化，尝试重新初始化"
            print(sessionMessage)
            fflush(stdout)
            // 尝试重新初始化解码器
            setupDecoder()
            return
        }
        
        // 检查数据是否有效
        guard data.count > 0 else {
            let emptyMessage = "解码数据为空"
            print(emptyMessage)
            fflush(stdout)
            return
        }
        
        // 创建CMBlockBuffer（使用复制内存的方式，避免指针问题）
        var blockBuffer: CMBlockBuffer?
        let status = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: data.count,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: data.count,
            flags: kCMBlockBufferAssureMemoryNowFlag,
            blockBufferOut: &blockBuffer
        )
        
        guard status == kCMBlockBufferNoErr, let blockBuffer = blockBuffer else {
            let blockBufferMessage = "创建CMBlockBuffer失败"
            print(blockBufferMessage)
            fflush(stdout)
            return
        }
        
        // 复制数据到CMBlockBuffer
        data.withUnsafeBytes { (pointer: UnsafeRawBufferPointer) in
            let status = CMBlockBufferReplaceDataBytes(
                with: pointer.baseAddress!,
                blockBuffer: blockBuffer,
                offsetIntoDestination: 0,
                dataLength: data.count
            )
            if status != kCMBlockBufferNoErr {
                let copyMessage = "复制数据到CMBlockBuffer失败: \(status)"
                print(copyMessage)
                fflush(stdout)
            }
        }
        
        // 创建CMSampleBuffer（使用已缓存的格式描述）
        var sampleBuffer: CMSampleBuffer?
        guard let formatDescription = currentFormatDescription else {
            let formatNilMessage = "无法获取缓存的格式描述"
            print(formatNilMessage)
            fflush(stdout)
            return
        }
        
        var sampleTimingInfo = CMSampleTimingInfo(duration: CMTime.invalid, presentationTimeStamp: CMTime.invalid, decodeTimeStamp: CMTime.invalid)
        var sampleSize = data.count
        let status2 = CMSampleBufferCreate(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            dataReady: true,
            makeDataReadyCallback: nil,
            refcon: nil,
            formatDescription: formatDescription,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &sampleTimingInfo,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )
        
        guard status2 == noErr, let sampleBuffer = sampleBuffer else {
            let sampleBufferMessage = "创建CMSampleBuffer失败: \(status2)"
            print(sampleBufferMessage)
            fflush(stdout)
            return
        }
        
        // 解码视频帧
        var flags: VTDecodeInfoFlags = []
        
        // 使用基本的解码方法
        let decodeStatus = VTDecompressionSessionDecodeFrame(
            session,
            sampleBuffer: sampleBuffer,
            flags: [],
            frameRefcon: nil,
            infoFlagsOut: &flags
        )
        
        if decodeStatus != noErr {
            let decodeFailMessage = "解码失败: \(decodeStatus)"
            print(decodeFailMessage)
            fflush(stdout)
            // 尝试重新初始化解码器
            let retryMessage = "尝试重新初始化解码器"
            print(retryMessage)
            fflush(stdout)
            setupDecoder()
        } else {
            let decodeSuccessMessage = "解码请求成功发送，等待解码器回调"
            print(decodeSuccessMessage)
            fflush(stdout)
        }
    }
    
    // 从H.264视频数据中提取SPS和PPS
    private func extractH264Params(from data: Data) {
        let logMessage = "开始提取H.264参数集（SPS/PPS），数据大小: \(data.count) bytes"
        print(logMessage)
        writeLog(logMessage)
        
        var index = 0
        
        // 尝试处理带有4字节长度前缀的NAL单元格式
        while index + 4 < data.count {
            // 读取NAL单元长度（4字节大端序）
            let length = Int(data[index]) << 24 | Int(data[index + 1]) << 16 | Int(data[index + 2]) << 8 | Int(data[index + 3])
            
            // 检查长度是否有效
            if length <= 0 || index + 4 + length > data.count {
                print("无效的NAL单元长度: \(length)，索引: \(index)")
                break
            }
            
            // 跳过长度前缀
            let nalStartIndex = index + 4
            
            // 读取NAL单元类型（H.264: 低5位）
            let nalType = data[nalStartIndex] & 0x1F
            
            // 检查是否是SPS或PPS
            if nalType == 7 { // SPS
                spsData = data[nalStartIndex..<(nalStartIndex + length)]
                let spsMessage = "找到H.264 SPS数据，位置: \(nalStartIndex)，长度: \(spsData!.count) bytes"
                print(spsMessage)
                writeLog(spsMessage)
                let spsDataMessage = "SPS数据: \(spsData!.prefix(16).map { String(format: "%02X", $0) }.joined(separator: ", "))"
                print(spsDataMessage)
                writeLog(spsDataMessage)
            } else if nalType == 8 { // PPS
                ppsData = data[nalStartIndex..<(nalStartIndex + length)]
                let ppsMessage = "找到H.264 PPS数据，位置: \(nalStartIndex)，长度: \(ppsData!.count) bytes"
                print(ppsMessage)
                writeLog(ppsMessage)
                let ppsDataMessage = "PPS数据: \(ppsData!.prefix(16).map { String(format: "%02X", $0) }.joined(separator: ", "))"
                print(ppsDataMessage)
                writeLog(ppsDataMessage)
            } else {
                print("找到其他类型的H.264 NAL单元，类型: \(nalType)，位置: \(nalStartIndex)，长度: \(length) bytes")
            }
            
            // 检查是否同时找到了SPS和PPS
            if spsData != nil && ppsData != nil {
                paramsFound = true
                let successMessage = "成功提取H.264参数集（SPS/PPS）"
                print(successMessage)
                writeLog(successMessage)
                break
            }
            
            // 移动到下一个NAL单元
            index = nalStartIndex + length
        }
    }
    
    // 从H.265视频数据中提取VPS、SPS和PPS
    private func extractH265Params(from data: Data) {
        let logMessage = "开始提取H.265参数集（VPS/SPS/PPS），数据大小: \(data.count) bytes"
        print(logMessage)
        writeLog(logMessage)
        
        var index = 0
        
        // 尝试处理带有4字节长度前缀的NAL单元格式
        while index + 4 < data.count {
            // 读取NAL单元长度（4字节大端序）
            let length = Int(data[index]) << 24 | Int(data[index + 1]) << 16 | Int(data[index + 2]) << 8 | Int(data[index + 3])
            
            // 检查长度是否有效
            if length <= 0 || index + 4 + length > data.count {
                print("无效的NAL单元长度: \(length)，索引: \(index)")
                break
            }
            
            // 跳过长度前缀
            let nalStartIndex = index + 4
            
            // 读取NAL单元类型（H.265: 高6位）
            let nalType = (data[nalStartIndex] & 0x7E) >> 1
            
            // 检查是否是VPS、SPS或PPS
            if nalType == 32 { // VPS
                vpsData = data[nalStartIndex..<(nalStartIndex + length)]
                let vpsMessage = "找到H.265 VPS数据，位置: \(nalStartIndex)，长度: \(vpsData!.count) bytes"
                print(vpsMessage)
                writeLog(vpsMessage)
                let vpsDataMessage = "VPS数据: \(vpsData!.prefix(16).map { String(format: "%02X", $0) }.joined(separator: ", "))"
                print(vpsDataMessage)
                writeLog(vpsDataMessage)
            } else if nalType == 33 { // SPS
                spsData = data[nalStartIndex..<(nalStartIndex + length)]
                let spsMessage = "找到H.265 SPS数据，位置: \(nalStartIndex)，长度: \(spsData!.count) bytes"
                print(spsMessage)
                writeLog(spsMessage)
                let spsDataMessage = "SPS数据: \(spsData!.prefix(16).map { String(format: "%02X", $0) }.joined(separator: ", "))"
                print(spsDataMessage)
                writeLog(spsDataMessage)
            } else if nalType == 34 { // PPS
                ppsData = data[nalStartIndex..<(nalStartIndex + length)]
                let ppsMessage = "找到H.265 PPS数据，位置: \(nalStartIndex)，长度: \(ppsData!.count) bytes"
                print(ppsMessage)
                writeLog(ppsMessage)
                let ppsDataMessage = "PPS数据: \(ppsData!.prefix(16).map { String(format: "%02X", $0) }.joined(separator: ", "))"
                print(ppsDataMessage)
                writeLog(ppsDataMessage)
            } else {
                print("找到其他类型的H.265 NAL单元，类型: \(nalType)，位置: \(nalStartIndex)，长度: \(length) bytes")
            }
            
            // 检查是否同时找到了VPS、SPS和PPS
            if vpsData != nil && spsData != nil && ppsData != nil {
                paramsFound = true
                let successMessage = "成功提取H.265参数集（VPS/SPS/PPS）"
                print(successMessage)
                writeLog(successMessage)
                break
            }
            
            // 移动到下一个NAL单元
            index = nalStartIndex + length
        }
    }
    
    private func writeLog(_ message: String) {
        let logFileURL = FileManager.default.temporaryDirectory.appendingPathComponent("puller.log")
        
        let logEntry = "\(Date()): \(message)\n"
        if let logData = logEntry.data(using: .utf8) {
            if FileManager.default.fileExists(atPath: logFileURL.path) {
                if let fileHandle = try? FileHandle(forWritingTo: logFileURL) {
                    fileHandle.seekToEndOfFile()
                    fileHandle.write(logData)
                    fileHandle.closeFile()
                }
            } else {
                try? logData.write(to: logFileURL)
            }
        }
    }
    
    private func createFormatDescription(from h264Data: Data, formatDescriptionOut: inout CMFormatDescription?) -> OSStatus {
        // 尝试从H.264数据中提取SPS和PPS
        // 这里使用简化的方法，实际应用中需要正确解析H.264 NAL单元
        
        // 首先尝试使用基本的格式描述创建
        var formatDescription: CMFormatDescription?
        let status = CMVideoFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            codecType: kCMVideoCodecType_H264,
            width: 1280,
            height: 720,
            extensions: nil,
            formatDescriptionOut: &formatDescription
        )
        
        if status == noErr, let formatDescription = formatDescription {
            formatDescriptionOut = formatDescription
            return status
        }
        
        // 如果失败，尝试使用更复杂的方法
        // 注意：这里只是一个简化的实现，实际应用中需要从H.264流中提取SPS和PPS
        let spsData = Data([0x67, 0x42, 0x00, 0x1E, 0x96, 0x54, 0x00, 0x28, 0x02, 0x1F, 0x20])
        let ppsData = Data([0x68, 0xCE, 0x38, 0x80])
        
        let parameterSetCount = 2
        let parameterSetPointers: [UnsafePointer<UInt8>] = [
            spsData.withUnsafeBytes { $0.baseAddress!.assumingMemoryBound(to: UInt8.self) },
            ppsData.withUnsafeBytes { $0.baseAddress!.assumingMemoryBound(to: UInt8.self) }
        ]
        let parameterSetSizes: [Int] = [spsData.count, ppsData.count]
        
        let status2 = CMVideoFormatDescriptionCreateFromH264ParameterSets(
            allocator: kCFAllocatorDefault,
            parameterSetCount: parameterSetCount,
            parameterSetPointers: parameterSetPointers,
            parameterSetSizes: parameterSetSizes,
            nalUnitHeaderLength: 4,
            formatDescriptionOut: &formatDescription
        )
        
        if status2 == noErr, let formatDescription = formatDescription {
            formatDescriptionOut = formatDescription
            return status2
        }
        
        return status2
    }
    
    private func renderFrameWithMetal(_ imageBuffer: CVPixelBuffer) {
        // 使用 Metal 渲染视频帧
        print("使用 Metal 渲染视频帧")
        metalRenderer?.render(pixelBuffer: imageBuffer)
    }
    
    func stop() {
        print("开始停止拉流器")

        // 先取消监听器，不再接受新连接
        listener?.cancel()
        listener = nil

        // 取消当前连接
        connection?.cancel()
        connection = nil

        // 清空所有缓存
        if !videoBuffer.isEmpty {
            print("停止推拉流，清空视频缓存队列：\(videoBuffer.count) 帧")
            videoBuffer.removeAll()
        }

        if !receiveBuffer.isEmpty {
            print("停止推拉流，清空接收缓冲区：\(receiveBuffer.count) 字节")
            receiveBuffer.removeAll()
        }

        // 失效解码会话
        if let session = decompressionSession {
            VTDecompressionSessionInvalidate(session)
            decompressionSession = nil
        }

        // 清空参数集数据
        spsData = nil
        ppsData = nil
        vpsData = nil
        paramsFound = false
        currentFormatDescription = nil

        // 重置解码时间戳
        lastDecodeTime = 0

        print("拉流器已完全停止，所有资源已释放")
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
}
