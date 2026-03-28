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
    
    // 推流预览层
    private var pushPreviewLayer: AVCaptureVideoPreviewLayer?
    
    // 是否正在推拉流
    private var isStreaming = false
    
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
        let windowHeight = (screenHeight - 120) / 2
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
        let rotationTransform = CGAffineTransform(rotationAngle:.pi)
        pullContainerView.transform = rotationTransform
        view.addSubview(pullContainerView)
        
        // 拉流标签
        let pullLabel = UILabel(frame: CGRect(x: 20, y: windowHeightWithMargin + 25, width: 100, height: 24))
        pullLabel.text = "拉流显示"
        pullLabel.textColor = .white
        pullLabel.font = UIFont.boldSystemFont(ofSize: 16)
        view.addSubview(pullLabel)
        
        // 状态标签
        let statusLabel = UILabel(frame: CGRect(x: 20, y: screenHeight - 80, width: screenWidth - 40, height: 30))
        statusLabel.text = "状态: 已停止"
        statusLabel.textColor = .white
        statusLabel.textAlignment = .center
        statusLabel.font = UIFont.systemFont(ofSize: 14)
        view.addSubview(statusLabel)
        self.statusLabel = statusLabel
        
        // 开关按钮
        let switchButton = UISwitch(frame: CGRect(x: (screenWidth - 60) / 2, y: screenHeight - 50, width: 60, height: 40))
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
    private func toggleStreaming() {
        if isStreaming {
            stopStreaming()
        } else {
            startStreaming()
        }
    }
    
    private func startStreaming() {
        print("开始推拉流")
        
        // 先启动拉流服务器
        videoPuller?.start()
        
        // 延迟一下再启动推流客户端，确保服务器已经启动
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            // 开始推流
            self.videoPusher?.start()
        }
        
        isStreaming = true
        switchButton?.isOn = true
        statusLabel?.text = "状态: 运行中"
        statusLabel?.textColor = .green
    }
    
    private func stopStreaming() {
        print("停止推拉流")
        
        // 停止推流
        videoPusher?.stop()
        
        // 停止拉流
        videoPuller?.stop()
        
        isStreaming = false
        switchButton?.isOn = false
        statusLabel?.text = "状态: 已停止"
        statusLabel?.textColor = .white
    }
}
