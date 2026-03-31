//
//  NetworkConfigMethods.swift
//  VSVideoPushPull
//
//  Created by joy on 2026/3/27.
//  网络配置方法扩展 - 简化版本

import UIKit

extension ViewController {
    
    /// 显示网络配置提示
    @objc func showConfigView() {
        // 由于现在使用主界面的NetworkConfigView，这个对话框不再需要
        // 显示提示信息，指导用户使用顶部的网络配置控件
        statusLabel?.text = "请使用顶部的网络配置控件修改IP和端口"
        statusLabel?.textColor = .yellow
        
        // 2秒后恢复原来的状态
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            if self.isStreaming {
                let codecName = self.currentCodecType == .h264 ? "H.264" : "H.265"
                self.statusLabel?.text = "状态: 运行中 (\(codecName))"
                self.statusLabel?.textColor = .green
            } else {
                self.statusLabel?.text = "状态: 已停止"
                self.statusLabel?.textColor = .white
            }
        }
    }
    
    /// 保存网络配置（简化版本）
    @objc func saveConfig() {
        // 这个方法现在由NetworkConfigView处理
        // 保留方法签名以避免运行时错误
        print("网络配置已由NetworkConfigView处理")
    }
    
    /// 隐藏网络配置视图
    @objc func hideConfigView() {
        // 这个方法现在由NetworkConfigView处理
        // 保留方法签名以避免运行时错误
        print("网络配置视图隐藏已由NetworkConfigView处理")
    }
}