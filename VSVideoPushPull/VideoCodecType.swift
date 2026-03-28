//
//  VideoCodecType.swift
//  VSVideoPushPull
//
//  Created by joy on 2026/3/28.
//
//  视频编码器类型定义 - 支持H.264和H.265(HEVC)
//

import Foundation
import VideoToolbox

/// 视频编码器类型枚举
enum VideoCodecType {
    case h264
    case h265
    
    var codecType: FourCharCode {
        switch self {
        case .h264:
            return kCMVideoCodecType_H264
        case .h265:
            return kCMVideoCodecType_HEVC
        }
    }
    
    var profileLevel: CFString {
        switch self {
        case .h264:
            return kVTProfileLevel_H264_Baseline_AutoLevel
        case .h265:
            return kVTProfileLevel_HEVC_Main_AutoLevel
        }
    }
    
    var displayName: String {
        switch self {
        case .h264:
            return "H.264"
        case .h265:
            return "H.265"
        }
    }
}
