//
//  MetalVideoRenderer.swift
//  VSVideoPushPull
//
//  Created by joy on 2026/3/28.
//
//  Metal视频渲染器 - 使用GPU高效渲染视频帧
//
//  主要功能：
//  1. Metal设备初始化 - 创建GPU设备和命令队列
//  2. 纹理缓存管理 - 高效创建和管理Metal纹理
//  3. 渲染管道设置 - 配置顶点和片段着色器
//  4. 视频帧渲染 - 将CVPixelBuffer转换为Metal纹理并渲染
//  5. 方向校正 - 通过纹理坐标调整修复视频旋转问题
//

import Foundation
import Metal
import MetalKit
import CoreVideo

/// Metal视频渲染器 - 使用GPU硬件加速渲染视频帧
class MetalVideoRenderer: NSObject, MTKViewDelegate {
    
    // MARK: - Metal相关属性
    
    /// Metal设备 - 代表GPU硬件
    private var device: MTLDevice!
    
    /// 命令队列 - 用于提交渲染命令到GPU
    private var commandQueue: MTLCommandQueue!
    
    /// 渲染管道状态 - 包含编译后的着色器程序
    private var pipelineState: MTLRenderPipelineState!
    
    /// 纹理缓存 - 用于高效地从CVPixelBuffer创建Metal纹理
    private var textureCache: CVMetalTextureCache!
    
    // MARK: - 视图相关属性
    
    /// Metal渲染视图 - 显示渲染结果
    private var mtkView: MTKView!
    
    // MARK: - 视频帧相关属性
    
    /// 当前待渲染的像素缓冲区
    private var currentPixelBuffer: CVPixelBuffer?
    
    /// 像素缓冲区锁 - 保证线程安全的访问
    private let pixelBufferLock = NSLock()
    
    /// 视频宽高比 - 用于保持视频的正确比例
    private var videoAspectRatio: Float = 1.0

    /// 用户指定的画幅比例（nil 表示使用视频原始比例）
    private var userAspectRatio: Float? = nil

    /// 视频宽高比锁 - 保证线程安全的访问
    private let aspectRatioLock = NSLock()
    
    init?(frame: CGRect) {
        super.init()
        
        // 初始化 Metal 设备
        guard let device = MTLCreateSystemDefaultDevice() else {
            print("无法创建 Metal 设备")
            return nil
        }
        self.device = device
        
        // 创建命令队列
        guard let commandQueue = device.makeCommandQueue() else {
            print("无法创建命令队列")
            return nil
        }
        self.commandQueue = commandQueue
        
        // 创建纹理缓存
        var textureCache: CVMetalTextureCache?
        let status = CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &textureCache)
        guard status == kCVReturnSuccess, let cache = textureCache else {
            print("无法创建纹理缓存: \(status)")
            return nil
        }
        self.textureCache = cache
        
        // 设置 MTKView
        setupMTKView(frame: frame)
        
        // 创建渲染管道
        createRenderPipeline()
    }
    
    private func setupMTKView(frame: CGRect) {
        mtkView = MTKView(frame: frame, device: device)
        mtkView.delegate = self
        mtkView.framebufferOnly = false
        mtkView.colorPixelFormat = .bgra8Unorm
        mtkView.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        mtkView.enableSetNeedsDisplay = false
        mtkView.isPaused = false
    }
    
    private func createRenderPipeline() {
        // 从 bundle 中加载着色器
        guard let library = device.makeDefaultLibrary() else {
            print("无法加载默认着色器库")
            // 创建内联着色器
            createPipelineWithInlineShader()
            return
        }
        
        guard let vertexFunction = library.makeFunction(name: "vertexShader"),
              let fragmentFunction = library.makeFunction(name: "fragmentShader") else {
            print("无法找到着色器函数，使用内联着色器")
            createPipelineWithInlineShader()
            return
        }
        
        let pipelineDescriptor = MTLRenderPipelineDescriptor()
        pipelineDescriptor.vertexFunction = vertexFunction
        pipelineDescriptor.fragmentFunction = fragmentFunction
        pipelineDescriptor.colorAttachments[0].pixelFormat = mtkView.colorPixelFormat
        
        do {
            pipelineState = try device.makeRenderPipelineState(descriptor: pipelineDescriptor)
        } catch {
            print("无法创建渲染管道状态: \(error)")
            createPipelineWithInlineShader()
        }
    }
    
    private func createPipelineWithInlineShader() {
        // 内联着色器代码 - 修复视频90度旋转问题
        // 通过调整纹理坐标来纠正视频方向
        let shaderSource = """
        #include <metal_stdlib>
        using namespace metal;

        typedef struct {
            float4 position [[position]];
            float2 texCoord;
        } VertexOut;

        vertex VertexOut vertexShader(uint vertexID [[vertex_id]]) {
            // 顶点位置 - 全屏四边形（三角形带）
            const float4 positions[] = {
                float4(-1.0, -1.0, 0.0, 1.0),  // 左下
                float4( 1.0, -1.0, 0.0, 1.0),  // 右下
                float4(-1.0,  1.0, 0.0, 1.0),  // 左上
                float4( 1.0,  1.0, 0.0, 1.0)   // 右上
            };

            // 纹理坐标 - 修复90度旋转问题
            const float2 texCoords[] = {
                float2(1.0, 0.0),  // 左下顶点 → 右上纹理（逆时针旋转90度）
                float2(1.0, 1.0),  // 右下顶点 → 右下纹理
                float2(0.0, 0.0),  // 左上顶点 → 左上纹理
                float2(0.0, 1.0)   // 右上顶点 → 左下纹理
            };

            VertexOut out;
            out.position = positions[vertexID];
            out.texCoord = texCoords[vertexID];
            return out;
        }

        fragment float4 fragmentShader(VertexOut in [[stage_in]],
                                       texture2d<float> texture [[texture(0)]]) {
            constexpr sampler textureSampler(mag_filter::linear, min_filter::linear);
            return texture.sample(textureSampler, in.texCoord);
        }
        """

        do {
            let library = try device.makeLibrary(source: shaderSource, options: nil)
            guard let vertexFunction = library.makeFunction(name: "vertexShader"),
                  let fragmentFunction = library.makeFunction(name: "fragmentShader") else {
                print("无法从内联着色器创建函数")
                return
            }

            let pipelineDescriptor = MTLRenderPipelineDescriptor()
            pipelineDescriptor.vertexFunction = vertexFunction
            pipelineDescriptor.fragmentFunction = fragmentFunction
            pipelineDescriptor.colorAttachments[0].pixelFormat = mtkView.colorPixelFormat

            pipelineState = try device.makeRenderPipelineState(descriptor: pipelineDescriptor)
            print("内联着色器管道创建成功")
        } catch {
            print("无法创建内联着色器管道: \(error)")
        }
    }
    
    func getMTKView() -> MTKView {
        return mtkView
    }

    /// 设置画幅比例
    /// - Parameter aspectRatio: 画幅比例（宽/高），传入 nil 表示使用视频原始比例
    func setAspectRatio(_ aspectRatio: Float?) {
        aspectRatioLock.lock()
        userAspectRatio = aspectRatio
        let targetRatio = aspectRatio ?? videoAspectRatio
        aspectRatioLock.unlock()

        // 调整 mtkView 的尺寸来实现画幅比例，不使用着色器裁剪
        updateViewAspectRatio(targetRatio)

        print("画幅比例已设置: \(aspectRatio == nil ? "自动" : String(format: "%.2f", aspectRatio!))")
    }

    /// 更新视图画幅比例
    private func updateViewAspectRatio(_ targetRatio: Float) {
        guard let superview = mtkView.superview else { return }

        let superviewBounds = superview.bounds
        let superviewWidth = superviewBounds.width
        let superviewHeight = superviewBounds.height

        var newWidth: CGFloat
        var newHeight: CGFloat
        var newOriginX: CGFloat
        var newOriginY: CGFloat

        // 视频有90度旋转，所以实际显示的比例是反过来的
        // 视频原始是 1280x720 (16:9)，旋转后是 720x1280 (9:16)
        let rotatedTargetRatio = 1.0 / targetRatio

        if rotatedTargetRatio >= 1.0 {
            // 旋转后是横屏：宽度占满，高度按比例调整
            newWidth = superviewWidth
            newHeight = superviewWidth / CGFloat(rotatedTargetRatio)
            newOriginX = 0
            newOriginY = (superviewHeight - newHeight) / 2  // 垂直居中
        } else {
            // 旋转后是竖屏：高度占满，宽度按比例调整
            newHeight = superviewHeight
            newWidth = superviewHeight * CGFloat(rotatedTargetRatio)
            newOriginX = (superviewWidth - newWidth) / 2  // 水平居中
            newOriginY = 0
        }

        mtkView.frame = CGRect(x: newOriginX, y: newOriginY, width: newWidth, height: newHeight)
    }

    /// 获取当前画幅比例
    /// - Returns: 当前使用的画幅比例
    func getCurrentAspectRatio() -> Float {
        aspectRatioLock.lock()
        let ratio: Float
        if let userRatio = userAspectRatio {
            ratio = userRatio
        } else {
            ratio = videoAspectRatio
        }
        aspectRatioLock.unlock()
        return ratio
    }

    func render(pixelBuffer: CVPixelBuffer) {
        pixelBufferLock.lock()
        currentPixelBuffer = pixelBuffer
        
        // 更新视频宽高比
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        if height > 0 {
            aspectRatioLock.lock()
            videoAspectRatio = Float(width) / Float(height)
            aspectRatioLock.unlock()
        }
        
        pixelBufferLock.unlock()
    }
    
    // MARK: - MTKViewDelegate
    
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        // 处理视图大小变化
    }
    
    func draw(in view: MTKView) {
        guard let drawable = view.currentDrawable,
              let renderPassDescriptor = view.currentRenderPassDescriptor,
              let pipelineState = pipelineState else {
            return
        }
        
        pixelBufferLock.lock()
        let pixelBuffer = currentPixelBuffer
        pixelBufferLock.unlock()
        
        guard let pixelBuffer = pixelBuffer else {
            // 如果没有像素缓冲区，渲染黑色背景
            renderBlackScreen(renderPassDescriptor: renderPassDescriptor, drawable: drawable)
            return
        }
        
        // 从 CVPixelBuffer 创建 Metal 纹理
        var cvTextureOut: CVMetalTexture?
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        
        // 检查像素缓冲区格式
        let pixelFormat = CVPixelBufferGetPixelFormatType(pixelBuffer)
        var metalPixelFormat: MTLPixelFormat
        
        if pixelFormat == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange {
            // YpCbCr 格式
            metalPixelFormat = .r8Unorm
        } else {
            // BGRA 格式
            metalPixelFormat = .bgra8Unorm
        }
        
        let status = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault,
            textureCache,
            pixelBuffer,
            nil,
            metalPixelFormat,
            width,
            height,
            0,
            &cvTextureOut
        )
        
        guard status == kCVReturnSuccess,
              let cvTexture = cvTextureOut,
              let texture = CVMetalTextureGetTexture(cvTexture) else {
            print("无法从像素缓冲区创建纹理")
            renderBlackScreen(renderPassDescriptor: renderPassDescriptor, drawable: drawable)
            return
        }
        
        // 创建命令缓冲区
        guard let commandBuffer = commandQueue.makeCommandBuffer(),
              let renderEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: renderPassDescriptor) else {
            return
        }
        
        // 设置渲染状态
        renderEncoder.setRenderPipelineState(pipelineState)
        renderEncoder.setFragmentTexture(texture, index: 0)

        // 绘制全屏四边形（使用顶点着色器中的硬编码顶点）
        renderEncoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        
        renderEncoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }
    
    private func renderBlackScreen(renderPassDescriptor: MTLRenderPassDescriptor, drawable: CAMetalDrawable) {
        guard let commandBuffer = commandQueue.makeCommandBuffer(),
              let renderEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: renderPassDescriptor) else {
            return
        }
        
        renderEncoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }
}
