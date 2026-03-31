//
//  NetworkConfigView.swift
//  VSVideoPushPull
//
//  Created by joy on 2026/3/31.
//  网络配置视图组件

import UIKit

protocol NetworkConfigViewDelegate: AnyObject {
    func networkConfigView(_ configView: NetworkConfigView, didApplyConfig ip: String, port: String, pullerPort: String)
}

class NetworkConfigView: UIView {
    
    // MARK: - UI Components
    
    private var ipTextField: UITextField!
    private var portTextField: UITextField!
    private var pullerPortTextField: UITextField!
    private var applyButton: UIButton!
    
    // MARK: - Properties
    
    weak var delegate: NetworkConfigViewDelegate?
    
    // MARK: - Initialization
    
    override init(frame: CGRect) {
        super.init(frame: frame)
        setupUI()
        loadSavedConfig()
    }
    
    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupUI()
        loadSavedConfig()
    }
    
    // MARK: - UI Setup
    
    private func setupUI() {
        backgroundColor = .clear
        
        // IP地址标签
        let ipLabel = UILabel()
        ipLabel.text = "IP地址:"
        ipLabel.textColor = .white
        ipLabel.font = UIFont.systemFont(ofSize: 14)
        ipLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(ipLabel)
        
        // IP地址输入框
        ipTextField = UITextField()
        ipTextField.placeholder = "192.168.1.9"
        ipTextField.borderStyle = .roundedRect
        ipTextField.keyboardType = .numbersAndPunctuation
        ipTextField.backgroundColor = .white
        ipTextField.textColor = .black
        ipTextField.font = UIFont.systemFont(ofSize: 14)
        ipTextField.translatesAutoresizingMaskIntoConstraints = false
        addSubview(ipTextField)
        
        // 端口标签
        let portLabel = UILabel()
        portLabel.text = "端口:"
        portLabel.textColor = .white
        portLabel.font = UIFont.systemFont(ofSize: 14)
        portLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(portLabel)
        
        // 端口输入框
        portTextField = UITextField()
        portTextField.placeholder = "8090"
        portTextField.borderStyle = .roundedRect
        portTextField.keyboardType = .numberPad
        portTextField.backgroundColor = .white
        portTextField.textColor = .black
        portTextField.font = UIFont.systemFont(ofSize: 14)
        portTextField.translatesAutoresizingMaskIntoConstraints = false
        addSubview(portTextField)
        
        // 应用按钮
        applyButton = UIButton(type: .system)
        applyButton.setTitle("应用", for: .normal)
        applyButton.backgroundColor = .systemGreen
        applyButton.setTitleColor(.white, for: .normal)
        applyButton.layer.cornerRadius = 5
        applyButton.addTarget(self, action: #selector(applyButtonTapped), for: .touchUpInside)
        applyButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(applyButton)
        
        // 拉流端口标签
        let pullerPortLabel = UILabel()
        pullerPortLabel.text = "拉流端口:"
        pullerPortLabel.textColor = .white
        pullerPortLabel.font = UIFont.systemFont(ofSize: 14)
        pullerPortLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(pullerPortLabel)
        
        // 拉流端口输入框
        pullerPortTextField = UITextField()
        pullerPortTextField.placeholder = "8090"
        pullerPortTextField.borderStyle = .roundedRect
        pullerPortTextField.keyboardType = .numberPad
        pullerPortTextField.backgroundColor = .white
        pullerPortTextField.textColor = .black
        pullerPortTextField.font = UIFont.systemFont(ofSize: 14)
        pullerPortTextField.translatesAutoresizingMaskIntoConstraints = false
        addSubview(pullerPortTextField)
        
        // 设置约束
        NSLayoutConstraint.activate([
            // 第一行：IP地址和端口
            ipLabel.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            ipLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            ipLabel.widthAnchor.constraint(equalToConstant: 60),
            ipLabel.heightAnchor.constraint(equalToConstant: 30),
            
            ipTextField.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            ipTextField.leadingAnchor.constraint(equalTo: ipLabel.trailingAnchor, constant: 10),
            ipTextField.widthAnchor.constraint(equalToConstant: 120),
            ipTextField.heightAnchor.constraint(equalToConstant: 30),
            
            portLabel.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            portLabel.leadingAnchor.constraint(equalTo: ipTextField.trailingAnchor, constant: 10),
            portLabel.widthAnchor.constraint(equalToConstant: 40),
            portLabel.heightAnchor.constraint(equalToConstant: 30),
            
            portTextField.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            portTextField.leadingAnchor.constraint(equalTo: portLabel.trailingAnchor, constant: 10),
            portTextField.widthAnchor.constraint(equalToConstant: 60),
            portTextField.heightAnchor.constraint(equalToConstant: 30),
            
            applyButton.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            applyButton.leadingAnchor.constraint(equalTo: portTextField.trailingAnchor, constant: 10),
            applyButton.widthAnchor.constraint(equalToConstant: 60),
            applyButton.heightAnchor.constraint(equalToConstant: 30),
            
            // 第二行：拉流端口
            pullerPortLabel.topAnchor.constraint(equalTo: ipLabel.bottomAnchor, constant: 10),
            pullerPortLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            pullerPortLabel.widthAnchor.constraint(equalToConstant: 80),
            pullerPortLabel.heightAnchor.constraint(equalToConstant: 30),
            
            pullerPortTextField.topAnchor.constraint(equalTo: ipLabel.bottomAnchor, constant: 10),
            pullerPortTextField.leadingAnchor.constraint(equalTo: pullerPortLabel.trailingAnchor, constant: 10),
            pullerPortTextField.widthAnchor.constraint(equalToConstant: 60),
            pullerPortTextField.heightAnchor.constraint(equalToConstant: 30),
            
            // 容器高度
            bottomAnchor.constraint(equalTo: pullerPortLabel.bottomAnchor, constant: 10)
        ])
    }
    
    // MARK: - Configuration
    
    private func loadSavedConfig() {
        ipTextField.text = UserDefaults.standard.string(forKey: "server_ip_address") ?? "192.168.1.9"
        portTextField.text = UserDefaults.standard.string(forKey: "server_port_number") ?? "8090"
        pullerPortTextField.text = UserDefaults.standard.string(forKey: "puller_port_number") ?? "8090"
    }
    
    // MARK: - Actions
    
    @objc private func applyButtonTapped() {
        guard let ip = ipTextField.text, !ip.isEmpty,
              let port = portTextField.text, !port.isEmpty,
              let pullerPort = pullerPortTextField.text, !pullerPort.isEmpty else {
            return
        }
        
        // 保存配置到UserDefaults
        UserDefaults.standard.set(ip, forKey: "server_ip_address")
        UserDefaults.standard.set(port, forKey: "server_port_number")
        UserDefaults.standard.set(pullerPort, forKey: "puller_port_number")
        UserDefaults.standard.synchronize()
        
        // 通知代理
        delegate?.networkConfigView(self, didApplyConfig: ip, port: port, pullerPort: pullerPort)
        
        print("网络配置已应用: IP=\(ip), 端口=\(port), 拉流端口=\(pullerPort)")
    }
    
    // MARK: - Public Methods
    
    func getCurrentConfig() -> (ip: String, port: String, pullerPort: String) {
        return (
            ipTextField.text ?? "192.168.1.9",
            portTextField.text ?? "8090", 
            pullerPortTextField.text ?? "8090"
        )
    }
}