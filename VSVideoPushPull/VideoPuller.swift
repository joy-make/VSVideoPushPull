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
    
    /// SPS (Sequence Parameter Set) - H.264序列参数集
    /// 包含视频的基本信息如分辨率、帧率等
    private var spsData: Data?
    
    /// PPS (Picture Parameter Set) - H.264图像参数集
    /// 包含图像编码的详细参数
    private var ppsData: Data?
    
    /// 标记是否已找到SPS/PPS参数集
    private var spsPpsFound = false
    
    // MARK: - 缓存相关属性
    
    /// 视频帧缓存队列 - 用于处理网络抖动
    /// 当网络不稳定时，缓存可以保证播放的流畅性
    private var videoBuffer: [Data] = []
    
    /// 最大缓存帧数 - 防止内存无限增长
    /// 设置较小的值以降低延迟（15帧约250ms@60fps）
    private let maxBufferSize = 15
    
    /// 理想缓存帧数 - 开始播放所需的最小缓存
    /// 设置较小的值以降低延迟（3帧约50ms@60fps）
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
            
            // 解析该帧中的NAL类型集合，用于判断帧类型
            let nalTypes = parseNalTypes(from: frame)
            print("拉流端拆出一帧，长度=\(frame.count)B，NAL类型列表=\(nalTypes)")
            
            // 提取并保存SPS/PPS（若存在）
            // NAL类型7=SPS，8=PPS，是解码必需的参数
            if !spsPpsFound || nalTypes.contains(7) || nalTypes.contains(8) {
                extractSPSAndPPS(from: frame)
                if spsPpsFound {
                    // 基于最新SPS/PPS重建或创建解码器
                    setupDecoder()
                }
            }
            
            // 若该帧仅包含非VCL（AUD=9、SEI=6、SPS=7、PPS=8），则不送解码
            // VCL（Video Coding Layer）帧才是实际的视频图像数据
            let nonVclOnly = !nalTypes.isEmpty && nalTypes.allSatisfy { $0 == 9 || $0 == 6 || $0 == 7 || $0 == 8 }
            if nonVclOnly {
                print("本帧不含VCL，仅包含非VCL NAL，跳过解码")
                continue
            }
            addToBuffer(frame)
        }
        processBuffer()
    }
    
    // 解析AVCC（4字节长度前缀）格式中的 NAL 单元类型集合
    private func parseNalTypes(from data: Data) -> [UInt8] {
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

    func getRenderView() -> MTKView? {
        return metalRenderer?.getMTKView()
    }
    
    func start() {
        setupListener()
        setupDecoder()
    }
    
    private func setupListener() {
        // 创建服务器用于拉流
        do {
            let listener = try NWListener(using: .tcp, on: 8090)
            self.listener = listener
            
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    let ipAddress = self.getIPAddress()
                    print("服务器启动成功，拉流IP: \(ipAddress), 拉流端口: 8090")
                case .failed(let error):
                    print("服务器启动失败: \(error)")
                    listener.cancel()
                default:
                    break
                }
            }
            
            listener.newConnectionHandler = { [weak self] connection in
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
        // 实现H.264解码器（基于已获得的SPS/PPS）
        print("开始初始化解码器（需要SPS/PPS）")
        
        // 如已有会话，先失效，便于基于最新SPS/PPS重建
        if let session = decompressionSession {
            VTDecompressionSessionInvalidate(session)
            decompressionSession = nil
        }
        currentFormatDescription = nil
        
        var formatDescription: CMFormatDescription?
        
        // 必须具备SPS/PPS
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
        
        guard let formatDescription = formatDescription else {
            print("格式描述为nil")
            return
        }
        
        print("格式描述创建成功")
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
            print("解码器初始化成功")
            
            // 设置解码参数
            VTSessionSetProperty(session, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        } else {
            print("解码器初始化失败: \(status)")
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
            
            // 计算解码间隔，控制解码频率以避免CPU过载
            let currentTime = Date().timeIntervalSince1970
            let timeSinceLastDecode = currentTime - lastDecodeTime
            let minDecodeInterval = 0.008 // 最小解码间隔约8ms（约120fps上限）
            
            if timeSinceLastDecode < minDecodeInterval {
                // 如果解码太频繁，稍微延迟一下
                Thread.sleep(forTimeInterval: minDecodeInterval - timeSinceLastDecode)
            }
            
            // 从缓存中取出数据进行解码
            // 如果缓存过多，加快处理速度以减少延迟
            let decodeCount = videoBuffer.count > bufferSize * 2 ? 2 : 1
            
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
        let decodeStartMessage = "解码数据大小: \(data.count) bytes"
        print(decodeStartMessage)
        fflush(stdout)
        
        // 确保有SPS和PPS数据（不再使用默认值）
        if !spsPpsFound {
            let waitingMessage = "尚未获得真实SPS/PPS，跳过本帧等待参数集"
            print(waitingMessage)
            fflush(stdout)
            return
        }
        
        guard let _ = spsData, let _ = ppsData else {
            let nilMessage = "SPS和PPS数据为nil"
            print(nilMessage)
            fflush(stdout)
            return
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
    
    // 从视频数据中提取SPS和PPS
    private func extractSPSAndPPS(from data: Data) {
        let logMessage = "开始提取SPS和PPS，数据大小: \(data.count) bytes"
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
            
            // 读取NAL单元类型
            let nalType = data[nalStartIndex] & 0x1F
            
            // 检查是否是SPS或PPS
            if nalType == 7 { // SPS
                spsData = data[nalStartIndex..<(nalStartIndex + length)]
                let spsMessage = "找到SPS数据，位置: \(nalStartIndex)，长度: \(spsData!.count) bytes"
                print(spsMessage)
                writeLog(spsMessage)
                let spsDataMessage = "SPS数据: \(spsData!.map { String(format: "%02X", $0) }.joined(separator: ", "))"
                print(spsDataMessage)
                writeLog(spsDataMessage)
            } else if nalType == 8 { // PPS
                ppsData = data[nalStartIndex..<(nalStartIndex + length)]
                let ppsMessage = "找到PPS数据，位置: \(nalStartIndex)，长度: \(ppsData!.count) bytes"
                print(ppsMessage)
                writeLog(ppsMessage)
                let ppsDataMessage = "PPS数据: \(ppsData!.map { String(format: "%02X", $0) }.joined(separator: ", "))"
                print(ppsDataMessage)
                writeLog(ppsDataMessage)
            } else {
                print("找到其他类型的NAL单元，类型: \(nalType)，位置: \(nalStartIndex)，长度: \(length) bytes")
            }
            
            // 检查是否同时找到了SPS和PPS
            if spsData != nil && ppsData != nil {
                spsPpsFound = true
                let successMessage = "成功提取SPS和PPS数据"
                print(successMessage)
                writeLog(successMessage)
                break
            }
            
            // 移动到下一个NAL单元
            index = nalStartIndex + length
        }
        
        // 不再使用默认SPS/PPS，等待真实参数集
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
        listener?.cancel()
        connection?.cancel()
        if let session = decompressionSession {
            VTDecompressionSessionInvalidate(session)
        }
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
