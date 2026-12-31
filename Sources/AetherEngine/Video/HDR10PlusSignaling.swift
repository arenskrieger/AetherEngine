import Foundation
import AetherLibavcodec

/// Whether the master playlist names a source's HDR10+. `CODECS` has no way to say it, so Apple's HLS
/// signaling puts it in `SUPPLEMENTAL-CODECS`: the base layer's own codec string with the brand `cdm4`
/// (`hvc1.2.4.L153.B0/cdm4`), next to `VIDEO-RANGE=PQ`. Without it the variant reads as plain HDR10,
/// although every picture still carries its ST 2094-40 SEI.
///
/// The playlist is written before the producer reads a packet, so the load reads the head of the stream
/// for it, the walk `LoadOptions.convertsHDR10PlusToDolbyVision` uses.
enum HDR10PlusSignaling {

    static let brand = "cdm4"

    static func supplementalCodecs(primaryCodecs: String) -> String { "\(primaryCodecs)/\(brand)" }

    /// Whether the load reads the head for it. Not with `convertsHDR10PlusToDolbyVision`: that session's
    /// brand is Dolby Vision's (`db1p`). Not for a session that strips HDR10+, is live or was asked onto
    /// the software path, which serves no playlist.
    static func worthReadingHead(options: LoadOptions, sourceEligible: Bool) -> Bool {
        sourceEligible && !options.convertsHDR10PlusToDolbyVision && options.hdr10PlusHandling == .keep
            && !options.isLive && options.preferredDecodePath != .software
    }

    /// Whether the first video packets carry HDR10+ and no Dolby Vision units. Peeks, so playback gets the
    /// same packets next. Blocking; call off the main actor.
    static func headCarriesHDR10Plus(demuxer: Demuxer, videoStreamIndex: Int32) -> Bool {
        guard let stream = demuxer.stream(at: videoStreamIndex),
              let codecpar = stream.pointee.codecpar else { return false }
        let framing = A53SEIParser.nalFraming(
            codec: .hevc, extradata: codecpar.pointee.extradata, size: Int(codecpar.pointee.extradata_size))
        return HDR10PlusDolbyVisionPolicy.headShowsHDR10PlusAlone(
            demuxer: demuxer, videoStreamIndex: videoStreamIndex, codecpar: codecpar, framing: framing)
    }
}
