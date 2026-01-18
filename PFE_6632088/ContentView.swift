//
//  ContentView.swift
//  PFE_6632088
//

import SwiftUI
import AVKit
import WebKit
import Alamofire
import SDWebImageSwiftUI

// MARK: - Models
struct Movie: Identifiable, Decodable, Hashable {
    var id: String { "\(title_en)-\(release_date)" }

    let title_en: String
    let genre: String?
    let release_date: String
    let synopsis_en: String?
    let widescreen_url: String?
    let tr_mp4: String?
    let duration: String?           // normalized to String
    let now_showing: String?        // "1" for now-showing, ""/nil for upcoming

    // ⬇️ extra internal storage for a fallback image url if widescreen_url is empty
    private let fallback_image_url: String?

    enum CodingKeys: String, CodingKey {
        case title_en, genre, release_date, synopsis_en, widescreen_url, tr_mp4, duration
        case now_showing
    }

    var isNowShowing: Bool { (now_showing ?? "") == "1" }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title_en       = try c.decode(String.self, forKey: .title_en)
        genre          = try? c.decode(String.self, forKey: .genre)
        release_date   = (try? c.decode(String.self, forKey: .release_date)) ?? ""
        synopsis_en    = try? c.decode(String.self, forKey: .synopsis_en)
        widescreen_url = try? c.decode(String.self, forKey: .widescreen_url)
        tr_mp4         = try? c.decode(String.self, forKey: .tr_mp4)
        now_showing    = try? c.decode(String.self, forKey: .now_showing)

        if let s = try? c.decode(String.self, forKey: .duration) {
            duration = s
        } else if let n = try? c.decode(Int.self, forKey: .duration) {
            duration = String(n)
        } else if let d = try? c.decode(Double.self, forKey: .duration) {
            duration = String(Int(d))
        } else {
            duration = nil
        }

        // ---- Try alternate image keys (common for upcoming titles) ----
        struct AnyKey: CodingKey {
            var stringValue: String
            init?(stringValue: String) { self.stringValue = stringValue }
            var intValue: Int? { nil }
            init?(intValue: Int) { return nil }
        }
        let altKeys = [
            "poster_url","poster",
            "image_url","image",
            "landscape_url","landscape",
            "portrait_url","portrait",
            "thumbnail_url","thumbnail",
            "movie_image","movie_img",
            "widescreen_image"
        ]
        let dc = try decoder.container(keyedBy: AnyKey.self)
        var found: String? = nil
        for k in altKeys {
            if let v = try? dc.decode(String.self, forKey: AnyKey(stringValue: k)!),
               !v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                found = v
                break
            }
        }
        fallback_image_url = found
    }

    /// Best image URL (widescreen first, then fallbacks)
    var bestImageURL: URL? {
        func asURL(_ s: String?) -> URL? {
            guard let s, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return URL(string: s)
        }
        return asURL(widescreen_url) ?? asURL(fallback_image_url)
    }
}

struct Cinema: Identifiable, Codable, Hashable {
    var id: String { cinema_name_en }
    let cinema_name_en: String
    let zone_name_en: String?
    let brand_name_en: String?
    let cinema_tel: String?
    let cinema_content_main: String?
    let cinema_office_hour_en: String?
}

// MARK: - API Wrappers
struct MovieResponse: Decodable { let movies: [Movie]?, data: [Movie]? }
struct CinemaResponse: Decodable { let cinemas: [Cinema]?, data: [Cinema]? }

// MARK: - API Service
enum APIError: Error { case badURL, badResponse, decoding, empty }

final class APIService {
    static let shared = APIService()
    private init() {}

    // Alamofire – Movies
    func fetchMovies() async throws -> [Movie] {
        let url = "https://www.majorcineplex.com/apis/get_movie_available"
        return try await withCheckedThrowingContinuation { cont in
            AF.request(url)
                .validate()
                .responseDecodable(of: MovieResponse.self) { resp in
                    switch resp.result {
                    case .success(let decoded):
                        cont.resume(returning: decoded.movies ?? decoded.data ?? [])
                    case .failure(let err):
                        #if DEBUG
                        if let body = resp.data.flatMap({ String(data: $0, encoding: .utf8) }) {
                            print("Movies RAW:", body)
                        }
                        #endif
                        cont.resume(throwing: err)
                    }
                }
        }
    }

    // URLSession – Cinemas
    func fetchCinemas() async throws -> [Cinema] {
        guard let url = URL(string: "https://www.majorcineplex.com/apis/get_cinema") else {
            throw APIError.badURL
        }
        let (data, resp) = try await URLSession.shared.data(from: url)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw APIError.badResponse }

        let decoded = try JSONDecoder().decode(CinemaResponse.self, from: data)
        if let c = decoded.cinemas { return c }
        if let d = decoded.data { return d }
        throw APIError.decoding
    }
}

// MARK: - App State
@MainActor
final class AppVM: ObservableObject {
    @Published var allMovies: [Movie] = []
    @Published var allCinemas: [Cinema] = []
    @Published var isLoadingMovies = false
    @Published var isLoadingCinemas = false
    @Published var errorText: String?

    func loadMovies() async {
        isLoadingMovies = true; errorText = nil
        do { allMovies = try await APIService.shared.fetchMovies() }
        catch { errorText = "Movie load failed: \(error)"; allMovies = [] }
        isLoadingMovies = false
    }

    func loadCinemas() async {
        isLoadingCinemas = true; errorText = nil
        do { allCinemas = try await APIService.shared.fetchCinemas() }
        catch { errorText = "Cinema load failed: \(error)"; allCinemas = [] }
        isLoadingCinemas = false
    }
}

// MARK: - Utilities
extension Movie {
    var durationText: String {
        if let d = duration, let m = Int(d) { return "\(m) min" }
        return duration ?? "-"
    }
}

// MARK: - UIKit Bridges (for trailer + HTML)
struct AVPlayerViewControllerWrapper: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        vc.player = AVPlayer(url: url)
        return vc
    }
    func updateUIViewController(_ uiViewController: AVPlayerViewController, context: Context) {}
}

struct HTMLWebView: UIViewRepresentable {
    let html: String
    func makeUIView(context: Context) -> WKWebView { WKWebView() }
    func updateUIView(_ uiView: WKWebView, context: Context) {
        uiView.loadHTMLString(html, baseURL: nil)
    }
}

// MARK: - Shared brand-logo helper (used by row + detail)
func cinemaBrandAssetName(_ brand: String) -> String? {
    let b = brand.lowercased()
    if b.contains("quartier") { return "emq" }
    if b.contains("icon")     { return "icon" }
    if b.contains("imax")     { return "imax" }
    if b.contains("major")    { return "major" }
    if b.contains("paragon")  { return "paragon" }
    return nil
}

// MARK: - Movies
enum MovieSegment: String, CaseIterable { case now = "Now Showing", upcoming = "Upcoming" }

struct MoviesView: View {
    @EnvironmentObject var vm: AppVM
    @State private var segment: MovieSegment = .now
    @State private var navMovie: Movie?   // for push

    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    var body: some View {
        VStack(spacing: 12) {
            Picker("Segment", selection: $segment) {
                ForEach(MovieSegment.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)

            Group {
                if vm.isLoadingMovies {
                    ProgressView("Loading movies…").padding()
                } else if let err = vm.errorText {
                    Text(err).foregroundColor(.red).padding()
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 16) {
                            ForEach(filteredMovies) { m in
                                MovieCard(movie: m)
                                    .contentShape(Rectangle())
                                    .onTapGesture { navMovie = m }   // push segue
                            }
                        }
                        .padding(.horizontal)
                        .padding(.bottom, 8)
                    }
                    .refreshable { await vm.loadMovies() }
                }
            }
        }
        .task { if vm.allMovies.isEmpty { await vm.loadMovies() } }
        .navigationTitle("Minor Cineplex")
        .navigationDestination(item: $navMovie) { m in
            MovieDetailView(movie: m)
        }
    }

    private var filteredMovies: [Movie] {
        vm.allMovies.filter { m in
            switch segment {
            case .now:      return m.isNowShowing
            case .upcoming: return !m.isNowShowing
            }
        }
    }
}

struct MovieCard: View {
    let movie: Movie

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                // Placeholder background
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color.gray.opacity(0.15))

                if let url = movie.bestImageURL {
                    WebImage(url: url)
                        .resizable()
                        .indicator(.activity)
                        .scaledToFill()
                } else {
                    // Simple fallback icon if upcoming has no image
                    Image(systemName: "film")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(height: 150)
            .clipped()
            .cornerRadius(10)

            Text("Release Date").font(.caption2).foregroundStyle(.secondary)
            Text(movie.release_date).font(.caption)

            Text(movie.title_en)
                .font(.subheadline).bold()
                .lineLimit(2)

            Text(movie.genre ?? "-")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}

struct MovieDetailView: View {
    let movie: Movie
    @State private var showPlayer = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ZStack {
                    // Poster or fallback
                    ZStack {
                        RoundedRectangle(cornerRadius: 12)
                            .fill(Color.gray.opacity(0.15))
                        if let url = movie.bestImageURL {
                            WebImage(url: url)
                                .resizable()
                                .indicator(.activity)
                                .scaledToFill()
                        } else {
                            Image(systemName: "film")
                                .font(.largeTitle)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(height: 220)
                    .clipped()
                    .cornerRadius(12)

                    // Center play if trailer exists
                    if movie.tr_mp4 != nil {
                        Circle()
                            .fill(Color.black.opacity(0.45))
                            .frame(width: 64, height: 64)
                        Image(systemName: "play.fill")
                            .font(.title)
                            .foregroundStyle(.white)
                    }
                }
                .onTapGesture {
                    if let link = movie.tr_mp4, URL(string: link) != nil { showPlayer = true }
                }

                Text(movie.title_en).font(.title2).bold()
                HStack(spacing: 8) {
                    Text(movie.genre ?? "-")
                    Text("•")
                    Text("Release: \(movie.release_date)")
                    Text("•")
                    Text(movie.durationText)
                }
                .font(.footnote)
                .foregroundStyle(.secondary)

                if let s = movie.synopsis_en, !s.isEmpty {
                    Text(s).font(.body)
                }
            }
            .padding()
        }
        .sheet(isPresented: $showPlayer) {
            if let link = movie.tr_mp4, let url = URL(string: link) {
                AVPlayerViewControllerWrapper(url: url).ignoresSafeArea()
            }
        }
        .navigationTitle("Movie Detail")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Cinemas
struct CinemasView: View {
    enum Segment: String, CaseIterable { case all = "All Cinemas", fav = "Favorites" }

    @EnvironmentObject var vm: AppVM
    @AppStorage("favoriteCinemas") private var favoriteNamesRaw: String = "[]"
    @State private var segment: Segment = .all
    @State private var navTarget: Cinema?   // push detail

    private var favoriteNames: Set<String> {
        get { (try? JSONDecoder().decode(Set<String>.self, from: Data(favoriteNamesRaw.utf8))) ?? [] }
        set {
            if let data = try? JSONEncoder().encode(newValue),
               let str = String(data: data, encoding: .utf8) { favoriteNamesRaw = str }
        }
    }

    private var shownCinemas: [Cinema] {
        let list = vm.allCinemas
        return segment == .fav ? list.filter { favoriteNames.contains($0.cinema_name_en) } : list
    }

    var body: some View {
        VStack {
            Picker("Segment", selection: $segment) {
                ForEach(Segment.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)

            Group {
                if vm.isLoadingCinemas {
                    ProgressView("Loading cinemas…").padding()
                } else if let err = vm.errorText {
                    Text(err).foregroundColor(.red).padding()
                } else {
                    List(shownCinemas) { c in
                        CinemaRow(
                            cinema: c,
                            isFavorite: favoriteNames.contains(c.cinema_name_en),
                            onToggle: { toggleFavorite(c) }
                        )
                        .contentShape(Rectangle())
                        .onTapGesture { navTarget = c }     // push (segue style)
                    }
                    .listStyle(.inset)
                    .refreshable { await vm.loadCinemas() }
                }
            }
        }
        .task { if vm.allCinemas.isEmpty { await vm.loadCinemas() } }
        .navigationTitle("Cinemas")
        .navigationDestination(item: $navTarget) { c in
            CinemaDetailView(
                cinema: c,
                isFav: favoriteNames.contains(c.cinema_name_en),
                onToggleFav: { toggleFavorite(c) }
            )
        }
    }

    private func toggleFavorite(_ c: Cinema) {
        var set = favoriteNames
        if set.contains(c.cinema_name_en) { set.remove(c.cinema_name_en) }
        else { set.insert(c.cinema_name_en) }
        if let data = try? JSONEncoder().encode(set),
           let str = String(data: data, encoding: .utf8) { favoriteNamesRaw = str }
    }
}

struct CinemaRow: View {
    let cinema: Cinema
    let isFavorite: Bool
    let onToggle: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            if let brand = cinema.brand_name_en,
               let logo = cinemaBrandAssetName(brand) {
                Image(logo)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 40, height: 40)
                    .cornerRadius(6)
            } else {
                Image(systemName: "building.2")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .frame(width: 40, height: 40)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(cinema.cinema_name_en).font(.headline).lineLimit(2)
                HStack(spacing: 6) {
                    Text(cinema.zone_name_en ?? "-")
                    Text("•")
                    Text(cinema.brand_name_en ?? "-")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()

            Button(action: onToggle) {
                Image(systemName: isFavorite ? "star.fill" : "star")
                    .font(.title3)
                    .foregroundStyle(isFavorite ? .yellow : .secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 6)
    }
}

struct CinemaDetailView: View {
    let cinema: Cinema
    let isFav: Bool
    let onToggleFav: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // Show brand logo if we have it
                if let brand = cinema.brand_name_en,
                   let logo = cinemaBrandAssetName(brand) {
                    Image(logo)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 60, height: 60)
                        .cornerRadius(8)
                }

                HStack(spacing: 12) {
                    Image(systemName: isFav ? "star.fill" : "star")
                        .foregroundStyle(isFav ? .yellow : .secondary)
                        .font(.title3)
                        .onTapGesture { onToggleFav() }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(cinema.cinema_name_en).font(.title3).bold()
                        HStack {
                            Text(cinema.zone_name_en ?? "-")
                            Text("•")
                            Text(cinema.brand_name_en ?? "-")
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }

                if let tel = cinema.cinema_tel, !tel.isEmpty {
                    Label(tel, systemImage: "phone.fill").font(.subheadline)
                }

                if let hours = cinema.cinema_office_hour_en, !hours.isEmpty {
                    Label(hours, systemImage: "clock.fill").font(.subheadline)
                }

                if let html = cinema.cinema_content_main, !html.isEmpty {
                    Text("Details").font(.headline).padding(.top, 8)
                    HTMLWebView(html: html)
                        .frame(minHeight: 200)
                        .cornerRadius(10)
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(.quaternary))
                } else {
                    Text("No additional details").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding()
        }
        .navigationTitle("Cinema Detail")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Root Tabs
struct RootView: View {
    var body: some View {
        TabView {
            NavigationStack { MoviesView() }
                .tabItem { Label("Movies", systemImage: "film") }

            NavigationStack { CinemasView() }
                .tabItem { Label("Cinemas", systemImage: "building.2") }
        }
    }
}
