import Foundation

// MARK: - Media Stream Type

enum MediaStreamType: String, Sendable, Codable {
    case video
    case audio
    case subtitle
    case other
}

// MARK: - Media Stream Info

struct MediaStreamInfo: Sendable, Codable, Equatable {
    let index: Int
    let streamType: MediaStreamType
    let codecName: String
    let codecLongName: String?
    let bitRate: Int64?
    
    // Video specific
    let width: Int?
    let height: Int?
    let frameRate: Double?
    
    // Audio specific
    let sampleRate: Int?
    let channels: Int?
    
    let duration: Double?
    var isAttachedPic: Bool = false
    var rotationDegrees: Int = 0

    var isQuarterTurnRotated: Bool {
        rotationDegrees == 90 || rotationDegrees == 270
    }

    var displayWidth: Int? {
        isQuarterTurnRotated ? height : width
    }

    var displayHeight: Int? {
        isQuarterTurnRotated ? width : height
    }

    static func evenDimension(_ value: Int) -> Int {
        max(2, (value / 2) * 2)
    }
}

// MARK: - Media Info (Probed metadata)

struct MediaInfo: Sendable, Codable, Equatable {
    let url: URL
    let formatName: String
    let duration: Double
    let fileSize: Int64?
    let bitRate: Int64?
    let streams: [MediaStreamInfo]
    
    var videoStreams: [MediaStreamInfo] {
        streams.filter { $0.streamType == .video }
    }
    
    var audioStreams: [MediaStreamInfo] {
        streams.filter { $0.streamType == .audio }
    }
    
    var subtitleStreams: [MediaStreamInfo] {
        streams.filter { $0.streamType == .subtitle }
    }

    var textSubtitleStreams: [MediaStreamInfo] {
        let bitmapCodecs: Set<String> = ["dvd_subtitle", "hdmv_pgs_subtitle", "dvb_subtitle", "pgssub", "dvdsub", "xsub"]
        return subtitleStreams.filter { !bitmapCodecs.contains($0.codecName.lowercased()) }
    }

    var hasTextSubtitleStream: Bool {
        !textSubtitleStreams.isEmpty
    }
    
    var primaryVideoStream: MediaStreamInfo? {
        videoStreams.first(where: { !$0.isAttachedPic }) ?? videoStreams.first
    }
    
    var primaryAudioStream: MediaStreamInfo? {
        audioStreams.first
    }
    
    var hasVideo: Bool {
        !videoStreams.isEmpty
    }

    var hasAttachedArtwork: Bool {
        streams.contains { $0.isAttachedPic }
    }

    var hasRealVideo: Bool {
        videoStreams.contains { !$0.isAttachedPic }
    }
    
    var hasAudio: Bool {
        !audioStreams.isEmpty
    }
    
    var hasSubtitles: Bool {
        !subtitleStreams.isEmpty
    }
    
    var isVideo: Bool {
        hasVideo
    }
    
    var isAudioOnly: Bool {
        hasAudio && !hasVideo
    }
}

// MARK: - ffprobe JSON Decodable DTOs

struct FFprobeOutputDTO: Codable {
    let streams: [FFprobeStreamDTO]?
    let format: FFprobeFormatDTO?
}

struct FFprobeSideDataDTO: Codable {
    let side_data_type: String?
    let rotation: Double?
}

struct FFprobeStreamDTO: Codable {
    let index: Int
    let codec_name: String?
    let codec_long_name: String?
    let codec_type: String?
    let width: Int?
    let height: Int?
    let r_frame_rate: String?
    let avg_frame_rate: String?
    let sample_rate: String?
    let channels: Int?
    let duration: String?
    let bit_rate: String?
    let disposition: [String: Int]?
    let side_data_list: [FFprobeSideDataDTO]?
    let tags: [String: String]?
}

struct FFprobeFormatDTO: Codable {
    let filename: String?
    let nb_streams: Int?
    let format_name: String?
    let format_long_name: String?
    let duration: String?
    let size: String?
    let bit_rate: String?
}
