//
//  ViewController.swift
//  VSVideoPushPull
//
//  Created by joy on 2026/3/27.
//

import UIKit
import MetalKit
import AVFoundation

class ViewController: UIViewController {
    
    // 推流和拉流对象
    private var videoPusher: VideoPusher?
    private var videoPuller: VideoPuller?
    
    // 视图
    private var pushPreviewView: UIView?
    private var pullRenderView: MTKView?
    private var switchButton: UISwitch?
    private var statusLabel: UILabel?
    private var codecSegmentedControl: UISegmentedControl?
    
    // 推流预览层
    private var pushPreviewLayer: AVCaptureVideoPreviewLayer?
    
    // 是否正在推拉流
    private var isStreaming = false
    
    // 当前编码器类型
    private var currentCodecType: VideoCodecType = .h264
    
    override func viewDidLoad() {
        super.viewDidLoad()
        
        setupVideoComponents()
        setupUI()
        
        // 自动开始推拉流
        startStreaming()
    }
    
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
    }
    
    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopStreaming()
    }
    
    private func setupUI() {
        view.backgroundColor = .black
        
        let screenWidth = view.bounds.width
        let screenHeight = view.bounds.height
        let windowWidth = screenWidth - 40
        let windowHeight = (screenHeight - 180) / 2
        let windowHeightWithMargin = windowHeight + 20
        
        // 推流预览窗口
        let pushContainerView = UIView(frame: CGRect(x: 20, y: 20, width: windowWidth, height: windowHeight))
        pushContainerView.backgroundColor = .darkGray
        pushContainerView.layer.cornerRadius = 8
        pushContainerView.clipsToBounds = true
        view.addSubview(pushContainerView)
        self.pushPreviewView = pushContainerView
        
        // 推流标签
        let pushLabel = UILabel(frame: CGRect(x: 20, y: 25, width: 100, height: 24))
        pushLabel.text = "推流预览"
        pushLabel.textColor = .white
        pushLabel.font = UIFont.boldSystemFont(ofSize: 16)
        view.addSubview(pushLabel)
        
        // 拉流显示窗口
        let pullContainerView = UIView(frame: CGRect(x: 20, y: windowHeightWithMargin + 20, width: windowWidth, height: windowHeight))
        pullContainerView.backgroundColor = .darkGray
        pullContainerView.layer.cornerRadius = 8
        pullContainerView.clipsToBounds = true
        view.addSubview(pullContainerView)
        
        // 拉流标签
        let pullLabel = UILabel(frame: CGRect(x: 20, y: windowHeightWithMargin + 25, width: 100, height: 24))
        pullLabel.text = "拉流显示"
        pullLabel.textColor = .white
        pullLabel.font = UIFont.boldSystemFont(ofSize: 16)
        view.addSubview(pullLabel)
        
        // 编码器类型选择控件
        let codecSegmentedControl = UISegmentedControl(items: ["H.264", "H.265"])
        codecSegmentedControl.frame = CGRect(x: 20, y: screenHeight - 140, width: screenWidth - 40, height: 32)
        codecSegmentedControl.selectedSegmentIndex = 0
        codecSegmentedControl.addTarget(self, action: #selector(codecChanged), for: .valueChanged)
        view.addSubview(codecSegmentedControl)
        self.codecSegmentedControl = codecSegmentedControl
        
        // 状态标签
        let statusLabel = UILabel(frame: CGRect(x: 20, y: screenHeight - 100, width: screenWidth - 40, height: 30))
        statusLabel.text = "状态: 已停止"
        statusLabel.textColor = .white
        statusLabel.textAlignment = .center
        statusLabel.font = UIFont.systemFont(ofSize: 14)
        view.addSubview(statusLabel)
        self.statusLabel = statusLabel
        
        // 开关按钮
        let switchButton = UISwitch(frame: CGRect(x: (screenWidth - 60) / 2, y: screenHeight - 60, width: 60, height: 40))
        switchButton.addTarget(self, action: #selector(toggleStreaming), for: .valueChanged)
        view.addSubview(switchButton)
        self.switchButton = switchButton
        
        // 添加推流预览层到推流预览窗口
        if let previewLayer = pushPreviewLayer, let pushView = pushPreviewView {
            previewLayer.frame = pushView.bounds
            pushView.layer.addSublayer(previewLayer)
        }
        
        // 添加拉流渲染视图到拉流显示窗口
        if let renderView = pullRenderView {
            renderView.frame = pullContainerView.bounds
            pullContainerView.addSubview(renderView)
        }
    }
    
    private func setupVideoComponents() {
        // 初始化推流对象
        videoPusher = VideoPusher()
        
        // 获取推流预览层
        pushPreviewLayer = videoPusher?.getPreviewLayer()
        
        // 初始化拉流对象（使用 Metal 渲染）
        let pullFrame = CGRect(x: 20, y: 0, width: view.bounds.width - 40, height: (view.bounds.height - 120) / 2)
        videoPuller = VideoPuller(frame: pullFrame)
        
        // 获取 Metal 渲染视图
        pullRenderView = videoPuller?.getRenderView()
    }
    
    @objc
    private func codecChanged() {
        guard let segmentedControl = codecSegmentedControl else { return }

        let wasStreaming = isStreaming

        // 如果正在推拉流，先停止
        if wasStreaming {
            print("切换编码器：停止当前推拉流")
            stopStreaming()

            // 增加延迟，确保旧连接完全断开，旧数据完全清理，服务器完全释放
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                print("切换编码器：等待结束，开始新的推拉流")
                self.resumeStreamingAfterCodecChange(segmentedControl: segmentedControl, wasStreaming: wasStreaming)
            }
        } else {
            // 如果没有在推拉流，直接切换编码器类型
            currentCodecType = segmentedControl.selectedSegmentIndex == 0 ? .h264 : .h265
            print("切换编码器类型为: \(currentCodecType == .h264 ? "H.264" : "H.265")")
            videoPusher?.setCodecType(currentCodecType)
            videoPuller?.setCodecType(currentCodecType)
            statusLabel?.text = "状态: \(currentCodecType == .h264 ? "H.264" : "H.265") 模式"
        }
    }

    private func resumeStreamingAfterCodecChange(segmentedControl: UISegmentedControl, wasStreaming: Bool) {
        // 更新编码器类型
        currentCodecType = segmentedControl.selectedSegmentIndex == 0 ? .h264 : .h265
        print("切换编码器类型为: \(currentCodecType == .h264 ? "H.264" : "H.265")")

        // 更新推流器和拉流器的编码器类型
        videoPusher?.setCodecType(currentCodecType)
        videoPuller?.setCodecType(currentCodecType)

        // 如果之前正在推拉流，重新开始
        if wasStreaming {
            startStreaming()
        }

        statusLabel?.text = "状态: \(currentCodecType == .h264 ? "H.264" : "H.265") 模式"
    }
    
    @objc
    private func toggleStreaming() {
        if isStreaming {
            stopStreaming()
        } else {
            startStreaming()
        }
    }
    
    private func startStreaming() {
        print("========== 开始推拉流 ==========")
        print("编码器类型: \(currentCodecType == .h264 ? "H.264" : "H.265")")

        // 设置编码器类型
        videoPusher?.setCodecType(currentCodecType)
        videoPuller?.setCodecType(currentCodecType)

        // 先启动拉流服务器
        print("启动拉流服务器...")
        videoPuller?.start()

        // 增加延迟确保服务器完全准备好，并给旧连接足够时间断开
        // 同时也给编码器足够时间产生第一帧并提取参数集
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            print("延迟结束，开始推流")
            self.videoPusher?.start()
        }

        isStreaming = true
        switchButton?.isOn = true
        let codecName = currentCodecType == .h264 ? "H.264" : "H.265"
        statusLabel?.text = "状态: 运行中 (\(codecName))"
        statusLabel?.textColor = .green
    }
    
    private func stopStreaming() {
        print("========== 停止推拉流 ==========")

        // 先停止推流（不再发送数据）
        print("停止推流器...")
        videoPusher?.stop()

        // 再停止拉流（不再接收数据）
        print("停止拉流器...")
        videoPuller?.stop()

        // 稍微延迟后更新UI，确保所有停止操作完成
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            self.isStreaming = false
            self.switchButton?.isOn = false
            self.statusLabel?.text = "状态: 已停止"
            self.statusLabel?.textColor = .white
            print("========== 推拉流已停止 ==========")
        }
    }
}
