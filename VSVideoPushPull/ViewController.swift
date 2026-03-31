//
//  ViewController.swift
//  VSVideoPushPull
//
//  Created by joy on 2026/3/27.
//

import UIKit
import MetalKit
import AVFoundation

class ViewController: UIViewController, NetworkConfigViewDelegate {

    // 推流和拉流对象
    private var videoPusher: VideoPusher?
    private var videoPuller: VideoPuller?

    // 视图
    private var pushPreviewView: UIView?
    private var pullRenderView: MTKView?
    private var switchButton: UISwitch?
    var statusLabel: UILabel?
    private var codecSegmentedControl: UISegmentedControl?
    private var aspectRatioSegmentedControl: UISegmentedControl?
    
    // 推流和拉流开关
    private var pushSwitch: UISwitch?
    private var pullSwitch: UISwitch?

    // 推流预览层
    private var pushPreviewLayer: AVCaptureVideoPreviewLayer?

    // 是否正在推拉流
    var isStreaming = false
    
    // 独立控制推流和拉流
    var isPushing = false
    var isPulling = false

    // 当前编码器类型
    var currentCodecType: VideoCodecType = .h264

    // 网络配置相关
    private var configButton: UIButton?
    var configView: UIView?
    private var networkConfigView: NetworkConfigView?

    // 预定义的画幅比例
    private let aspectRatios: [String] = ["自动", "16:9", "4:3", "1:1", "9:16"]
    private let aspectRatioValues: [Float?] = [nil, 16.0/9.0, 4.0/3.0, 1.0/1.0, 9.0/16.0]

    override func viewDidLoad() {
        super.viewDidLoad()
        
        setupVideoComponents()
        setupUI()
        
        // 不再自动开始推拉流，让用户通过开关控制
        // startStreaming()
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
        let windowHeight = (screenHeight - 280) / 2  // 增加底部控件空间
        let windowHeightWithMargin = windowHeight + 20
        
        
        // 推流预览窗口（下移为网络配置视图腾出空间）
        let pushContainerView = UIView(frame: CGRect(x: 20, y: 100, width: windowWidth, height: windowHeight))
        pushContainerView.backgroundColor = .darkGray
        pushContainerView.layer.cornerRadius = 8
        pushContainerView.clipsToBounds = true
        view.addSubview(pushContainerView)
        self.pushPreviewView = pushContainerView
        
        // 推流标签和开关
        let pushLabel = UILabel(frame: CGRect(x: 20, y: 105, width: 100, height: 24))
        pushLabel.text = "推流预览"
        pushLabel.textColor = .white
        pushLabel.font = UIFont.boldSystemFont(ofSize: 16)
        view.addSubview(pushLabel)
        
        // 推流开关
        let pushSwitch = UISwitch(frame: CGRect(x: 120, y: 175, width: 0, height: 0))
        pushSwitch.isOn = false
        pushSwitch.addTarget(self, action: #selector(togglePushing), for: .valueChanged)
        view.addSubview(pushSwitch)
        self.pushSwitch = pushSwitch
        
        // 拉流显示窗口（下移为网络配置视图腾出空间）
        let pullContainerView = UIView(frame: CGRect(x: 20, y: windowHeightWithMargin + 100, width: windowWidth, height: windowHeight))
        pullContainerView.backgroundColor = .darkGray
        pullContainerView.layer.cornerRadius = 8
        pullContainerView.clipsToBounds = true
        view.addSubview(pullContainerView)
        
        // 拉流标签和开关
        let pullLabel = UILabel(frame: CGRect(x: 20, y: windowHeightWithMargin + 105, width: 100, height: 24))
        pullLabel.text = "拉流显示"
        pullLabel.textColor = .white
        pullLabel.font = UIFont.boldSystemFont(ofSize: 16)
        view.addSubview(pullLabel)
        
        // 拉流开关
        let pullSwitch = UISwitch(frame: CGRect(x: 120, y: windowHeightWithMargin + 105, width: 0, height: 0))
        pullSwitch.isOn = false
        pullSwitch.addTarget(self, action: #selector(togglePulling), for: .valueChanged)
        view.addSubview(pullSwitch)
        self.pullSwitch = pullSwitch
        
        // 编码器类型选择控件
        let codecSegmentedControl = UISegmentedControl(items: ["H.264", "H.265"])
        codecSegmentedControl.frame = CGRect(x: 20, y: screenHeight - 140, width: screenWidth - 40, height: 32)
        codecSegmentedControl.selectedSegmentIndex = 0
        codecSegmentedControl.addTarget(self, action: #selector(codecChanged), for: .valueChanged)
        view.addSubview(codecSegmentedControl)
        self.codecSegmentedControl = codecSegmentedControl

        // 画幅比例选择控件
        let aspectRatioSegmentedControl = UISegmentedControl(items: aspectRatios)
        aspectRatioSegmentedControl.frame = CGRect(x: 20, y: screenHeight - 100, width: screenWidth - 40, height: 32)
        aspectRatioSegmentedControl.selectedSegmentIndex = 0
        aspectRatioSegmentedControl.addTarget(self, action: #selector(aspectRatioChanged), for: .valueChanged)
        view.addSubview(aspectRatioSegmentedControl)
        self.aspectRatioSegmentedControl = aspectRatioSegmentedControl

        // 状态标签
        let statusLabel = UILabel(frame: CGRect(x: 20, y: screenHeight - 60, width: screenWidth - 40, height: 24))
        statusLabel.text = "状态: 已停止"
        statusLabel.textColor = .white
        statusLabel.textAlignment = .center
        statusLabel.font = UIFont.systemFont(ofSize: 12)
        view.addSubview(statusLabel)
        self.statusLabel = statusLabel

        // 开关按钮
        let switchButton = UISwitch(frame: CGRect(x: (screenWidth - 60) / 2, y: screenHeight - 30, width: 60, height: 30))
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
        
        // 添加网络配置视图到顶部
        setupNetworkConfigView()
        
        // 添加网络配置按钮
        let configButton = UIButton(type: .system)
        configButton.frame = CGRect(x: screenWidth - 100, y: 10, width: 80, height: 30)
        configButton.setTitle("网络配置", for: .normal)
        configButton.backgroundColor = .systemBlue
        configButton.setTitleColor(.white, for: .normal)
        configButton.layer.cornerRadius = 5
        configButton.addTarget(self, action: #selector(showConfigView), for: .touchUpInside)
        view.addSubview(configButton)
        self.configButton = configButton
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
    private func aspectRatioChanged() {
        guard let segmentedControl = aspectRatioSegmentedControl else { return }

        let index = segmentedControl.selectedSegmentIndex
        let aspectRatio = aspectRatioValues[index]
        let ratioName = aspectRatios[index]

        print("切换画幅比例为: \(ratioName)")

        // 更新拉流器的画幅比例
        videoPuller?.setAspectRatio(aspectRatio)

        // 更新状态标签
        let codecName = currentCodecType == .h264 ? "H.264" : "H.265"
        statusLabel?.text = "状态: 运行中 (\(codecName)) - \(ratioName)"
    }

    @objc
    private func toggleStreaming() {
        if isStreaming {
            stopStreaming()
        } else {
            startStreaming()
        }
    }
    
    @objc
    private func togglePushing() {
        guard let pushSwitch = pushSwitch else { return }
        
        if pushSwitch.isOn {
            startPushing()
        } else {
            stopPushing()
        }
    }
    
    @objc
    private func togglePulling() {
        guard let pullSwitch = pullSwitch else { return }
        
        if pullSwitch.isOn {
            startPulling()
        } else {
            stopPulling()
        }
    }
    
    private func startPushing() {
        print("========== 开始推流 ==========")
        print("编码器类型: \(currentCodecType == .h264 ? "H.264" : "H.265")")

        // 设置编码器类型
        videoPusher?.setCodecType(currentCodecType)

        // 开始推流
        print("开始推流...")
        videoPusher?.start()

        isPushing = true
        pushSwitch?.isOn = true
        updateStatusLabel()
    }
    
    private func stopPushing() {
        print("========== 停止推流 ==========")

        // 停止推流
        print("停止推流器...")
        videoPusher?.stop()

        // 稍微延迟后更新UI，确保停止操作完成
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            self.isPushing = false
            self.pushSwitch?.isOn = false
            self.updateStatusLabel()
            print("========== 推流已停止 ==========")
        }
    }
    
    private func startPulling() {
        print("========== 开始拉流 ==========")
        print("编码器类型: \(currentCodecType == .h264 ? "H.264" : "H.265")")

        // 设置编码器类型
        videoPuller?.setCodecType(currentCodecType)

        // 开始拉流
        print("启动拉流服务器...")
        videoPuller?.start()

        isPulling = true
        pullSwitch?.isOn = true
        updateStatusLabel()
    }
    
    private func stopPulling() {
        print("========== 停止拉流 ==========")

        // 停止拉流
        print("停止拉流器...")
        videoPuller?.stop()

        // 稍微延迟后更新UI，确保停止操作完成
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            self.isPulling = false
            self.pullSwitch?.isOn = false
            self.updateStatusLabel()
            print("========== 拉流已停止 ==========")
        }
    }
    
    private func updateStatusLabel() {
        let codecName = currentCodecType == .h264 ? "H.264" : "H.265"
        
        if isPushing && isPulling {
            statusLabel?.text = "状态: 运行中 (\(codecName))"
            statusLabel?.textColor = .green
        } else if isPushing {
            statusLabel?.text = "状态: 推流中 (\(codecName))"
            statusLabel?.textColor = .orange
        } else if isPulling {
            statusLabel?.text = "状态: 拉流中 (\(codecName))"
            statusLabel?.textColor = .blue
        } else {
            statusLabel?.text = "状态: 已停止"
            statusLabel?.textColor = .white
        }
    }
    
    private func startStreaming() {
        print("========== 开始推拉流 ==========")
        
        // 使用新的独立控制方法
        startPulling()
        
        // 增加延迟确保服务器完全准备好，并给旧连接足够时间断开
        // 同时也给编码器足够时间产生第一帧并提取参数集
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            print("延迟结束，开始推流")
            self.startPushing()
        }

        isStreaming = true
        switchButton?.isOn = true
    }
    
    private func stopStreaming() {
        print("========== 停止推拉流 ==========")

        // 使用新的独立控制方法
        stopPushing()
        stopPulling()

        // 稍微延迟后更新UI，确保所有停止操作完成
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            self.isStreaming = false
            self.switchButton?.isOn = false
            print("========== 推拉流已停止 ==========")
        }
    }
    
    // MARK: - 网络配置视图
    
    private func setupNetworkConfigView() {
        let networkConfigView = NetworkConfigView()
        networkConfigView.delegate = self
        networkConfigView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(networkConfigView)
        self.networkConfigView = networkConfigView
        
        // 设置约束 - 将网络配置视图放在顶部
        NSLayoutConstraint.activate([
            networkConfigView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 10),
            networkConfigView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            networkConfigView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
            networkConfigView.heightAnchor.constraint(equalToConstant: 90)
        ])
    }
    
    // MARK: - NetworkConfigViewDelegate
    
    func networkConfigView(_ configView: NetworkConfigView, didApplyConfig ip: String, port: String, pullerPort: String) {
        statusLabel?.text = "配置已应用，重启推拉流生效"
        statusLabel?.textColor = .green
        
        print("应用网络配置: IP=\(ip), 端口=\(port), 拉流端口=\(pullerPort)")
        
        // 如果正在推拉流，提示用户重启
        if isStreaming {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                self.statusLabel?.text = "请重启推拉流以应用新配置"
                self.statusLabel?.textColor = .yellow
            }
        }
    }
    

    

}
