import Testing
import Foundation
import AetherLibavcodec
import AetherLibavutil
@testable import AetherEngine

/// An HDR10+ source's master names it: `SUPPLEMENTAL-CODECS="<hvc1 string>/cdm4"` (`HDR10PlusSignaling`).
/// Not for a Dolby Vision source, whose own brand stays, and not with `convertsHDR10PlusToDolbyVision`.
@Suite("HDR10+ named in SUPPLEMENTAL-CODECS (cdm4)", .serialized, .timeLimit(.minutes(3)))
@MainActor
struct HDR10PlusSignalingTests {

    // MARK: - The route

    private static func route(
        transfer: AVColorTransferCharacteristic = AVCOL_TRC_SMPTE2084, dvProfile: UInt8? = nil, signals: Bool
    ) throws -> HLSVideoEngine.CodecRoute {
        var parameters: UnsafeMutablePointer<AVCodecParameters>? = avcodec_parameters_alloc()
        defer { avcodec_parameters_free(&parameters) }
        let ptr = try #require(parameters)
        ptr.pointee.codec_type = AVMEDIA_TYPE_VIDEO
        ptr.pointee.codec_id = AV_CODEC_ID_HEVC
        ptr.pointee.width = 3840
        ptr.pointee.height = 2160
        ptr.pointee.level = 153
        ptr.pointee.color_primaries = AVCOL_PRI_BT2020
        ptr.pointee.color_trc = transfer
        ptr.pointee.color_space = AVCOL_SPC_BT2020_NCL
        if let dvProfile {
            let size = MemoryLayout<AVDOVIDecoderConfigurationRecord>.size
            let item = try #require(av_packet_side_data_new(
                &ptr.pointee.coded_side_data, &ptr.pointee.nb_coded_side_data, AV_PKT_DATA_DOVI_CONF, size, 0))
            memset(item.pointee.data, 0, size)
            item.pointee.data.withMemoryRebound(to: AVDOVIDecoderConfigurationRecord.self, capacity: 1) { record in
                record.pointee.dv_version_major = 1
                record.pointee.dv_profile = dvProfile
                record.pointee.dv_level = 6
                record.pointee.rpu_present_flag = 1
                record.pointee.bl_present_flag = 1
                record.pointee.dv_bl_signal_compatibility_id = 1
            }
        }
        let session = HLSVideoEngine(url: URL(fileURLWithPath: "/dev/null"), dvModeAvailable: true)
        session.signalsHDR10Plus = signals
        return try session.resolveCodecRoute(codecpar: UnsafePointer(ptr))
    }

    @Test("an HDR10 HEVC route carries its own codec string with the cdm4 brand")
    func namesHDR10Plus() throws {
        let route = try Self.route(signals: true)
        #expect(route.codecTagOverride == "hvc1")
        #expect(route.videoRange == .pq)
        #expect(route.primaryCodecs == "hvc1.2.4.L153")
        #expect(route.supplementalCodecs == "hvc1.2.4.L153/cdm4")
        #expect(route.dvVariant == .none)
    }

    @Test("without the finding the route is what it was")
    func plainHDR10() throws {
        let route = try Self.route(signals: false)
        #expect(route.primaryCodecs == "hvc1.2.4.L153")
        #expect(route.supplementalCodecs == nil)
    }

    @Test("only a PQ base without Dolby Vision takes the brand")
    func otherRoutesKeepTheirs() throws {
        #expect(try Self.route(transfer: AVCOL_TRC_ARIB_STD_B67, signals: true).supplementalCodecs == nil)
        #expect(try Self.route(transfer: AVCOL_TRC_BT709, signals: true).supplementalCodecs == nil)
        #expect(try Self.route(dvProfile: 8, signals: true).supplementalCodecs == "dvh1.08.06/db1p")
    }

    // MARK: - When the load reads the head

    private static func reads(eligible: Bool = true, _ edit: (inout LoadOptions) -> Void = { _ in }) -> Bool {
        var options = LoadOptions()
        edit(&options)
        return HDR10PlusSignaling.worthReadingHead(options: options, sourceEligible: eligible)
    }

    @Test("read with the conversion off, never with it on")
    func headGate() {
        #expect(Self.reads())
        #expect(!Self.reads { $0.convertsHDR10PlusToDolbyVision = true })
        #expect(!Self.reads(eligible: false))
        #expect(!Self.reads { $0.hdr10PlusHandling = .strip })
        #expect(!Self.reads { $0.isLive = true })
        #expect(!Self.reads { $0.preferredDecodePath = .software })
    }

    // MARK: - A whole load

    private static func load(_ base64: String, _ options: LoadOptions) async throws -> AetherEngine {
        let data = try #require(Data(base64Encoded: base64, options: .ignoreUnknownCharacters))
        let engine = try AetherEngine()
        _ = try await engine.load(source: .custom(DataIOReader(data: data), formatHint: "mp4"), options: options)
        return engine
    }

    @Test("a load finds the HDR10+ and its master names it, and that brand is not taken for Dolby Vision")
    func loadNamesHDR10Plus() async throws {
        let engine = try await Self.load(HDR10PlusProbeIntegrationTests.hdr10PlusBase64, LoadOptions(autoplay: false))
        defer { engine.stop() }
        #expect(engine.playbackBackend == .native)
        #expect(engine.sourceSignalsHDR10Plus)
        #expect(engine.nativeVideoSession?.masterCarriesSupplementalCodecs == true)
        #expect(engine.nativeVideoSession?.servedDolbyVisionNeedsMasterBrand == false)
        #expect(engine.dolbyVisionConversion == nil)
    }

    @Test("a plain HDR10 load, and one that strips HDR10+, name nothing")
    func loadNamesNothing() async throws {
        let plain = try await Self.load(HDR10PlusProbeIntegrationTests.hdr10Base64, LoadOptions(autoplay: false))
        defer { plain.stop() }
        #expect(!plain.sourceSignalsHDR10Plus)
        #expect(plain.nativeVideoSession?.masterCarriesSupplementalCodecs == false)

        var options = LoadOptions(autoplay: false)
        options.hdr10PlusHandling = .strip
        let stripped = try await Self.load(HDR10PlusProbeIntegrationTests.hdr10PlusBase64, options)
        defer { stripped.stop() }
        #expect(!stripped.sourceSignalsHDR10Plus)
        #expect(stripped.nativeVideoSession?.masterCarriesSupplementalCodecs == false)
    }

    @Test("with the conversion on the load never asks for cdm4")
    func conversionNeverSignals() async throws {
        var options = LoadOptions(autoplay: false)
        options.convertsHDR10PlusToDolbyVision = true
        let engine = try await Self.load(HDR10PlusProbeIntegrationTests.hdr10PlusBase64, options)
        defer { engine.stop() }
        #expect(!engine.sourceSignalsHDR10Plus)
        // Any brand left is the conversion's, on a display with Dolby Vision.
        #expect(engine.nativeVideoSession?.masterCarriesSupplementalCodecs
                == (engine.dolbyVisionConversion == .hdr10PlusToProfile81))
    }
}
