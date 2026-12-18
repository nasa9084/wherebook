import Foundation

/// The few Drive v3 calls the backup needs. With the drive.file scope, every listing only ever sees
/// files and folders that Wherebook created, so a folder the user made by hand is never matched
@MainActor
struct GoogleDriveClient {
    nonisolated static let folderMimeType = "application/vnd.google-apps.folder"

    let auth: GoogleAuth
    let session: URLSession

    enum DriveError: LocalizedError {
        case http(Int, String)
        case badResponse

        var errorDescription: String? {
            switch self {
            case .http(let status, let message): String(localized: "Google Drive がエラーを返しました（\(status) \(message)）。")
            case .badResponse: String(localized: "Google Drive からの応答を読めませんでした。")
            }
        }
    }

    struct File: Decodable {
        let id: String
        let name: String?
        let trashed: Bool?
        let mimeType: String?
        /// SHA-256 of the contents, in hex. Drive gives it for files with binary content (not for folders)
        let sha256Checksum: String?
    }

    private struct FileList: Decodable {
        let files: [File]
        let nextPageToken: String?
    }

    private struct ErrorBody: Decodable {
        struct Inner: Decodable { let message: String? }
        let error: Inner
    }

    // MARK: - Folders

    /// The folder at `path` below My Drive, creating the missing levels
    func folder(path: [String]) async throws -> String {
        var parent = "root"
        for name in path {
            if let existing = try await findChild(named: name, in: parent, mimeType: Self.folderMimeType) {
                parent = existing
            } else {
                parent = try await createFolder(named: name, in: parent)
            }
        }
        return parent
    }

    /// Whether a folder ID remembered earlier is still usable (not deleted, not in the trash).
    /// The user may have moved it in Drive; it keeps working wherever it is
    func folderIsUsable(id: String) async throws -> Bool {
        var components = URLComponents(string: "https://www.googleapis.com/drive/v3/files/\(id)")!
        components.queryItems = [URLQueryItem(name: "fields", value: "id,trashed,mimeType")]
        do {
            let file: File = try await send(URLRequest(url: components.url!))
            return file.trashed != true && file.mimeType == Self.folderMimeType
        } catch DriveError.http(404, _) {
            return false
        }
    }

    func findChild(named name: String, in parent: String, mimeType: String? = nil) async throws -> String? {
        try await findFile(named: name, in: parent, mimeType: mimeType)?.id
    }

    /// The file or folder called `name` in `parent`, with the checksum of its contents
    func findFile(named name: String, in parent: String, mimeType: String? = nil) async throws -> File? {
        var query = "name = '\(Self.escape(name))' and '\(Self.escape(parent))' in parents and trashed = false"
        if let mimeType {
            query += " and mimeType = '\(mimeType)'"
        }
        var components = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
        components.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "spaces", value: "drive"),
            URLQueryItem(name: "fields", value: "files(id,name,sha256Checksum)"),
            URLQueryItem(name: "pageSize", value: "10"),
        ]
        let list: FileList = try await send(URLRequest(url: components.url!))
        return list.files.first
    }

    /// The files (not folders) in `parent`, with the checksum of their contents
    func files(in parent: String) async throws -> [File] {
        var files: [File] = []
        var pageToken: String?
        repeat {
            var components = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
            components.queryItems = [
                URLQueryItem(
                    name: "q",
                    value: "'\(Self.escape(parent))' in parents and trashed = false and mimeType != '\(Self.folderMimeType)'"
                ),
                URLQueryItem(name: "spaces", value: "drive"),
                URLQueryItem(name: "fields", value: "nextPageToken,files(id,name,sha256Checksum)"),
                URLQueryItem(name: "pageSize", value: "1000"),
            ]
            if let pageToken {
                components.queryItems?.append(URLQueryItem(name: "pageToken", value: pageToken))
            }
            let list: FileList = try await send(URLRequest(url: components.url!))
            files += list.files
            pageToken = list.nextPageToken
        } while pageToken != nil
        return files
    }

    private func createFolder(named name: String, in parent: String) async throws -> String {
        var request = URLRequest(url: URL(string: "https://www.googleapis.com/drive/v3/files?fields=id")!)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "name": name, "mimeType": Self.folderMimeType, "parents": [parent],
        ])
        let file: File = try await send(request)
        return file.id
    }

    // MARK: - Files

    /// The contents of a file. Refuses one larger than `maxSize` (so a file put there by something else cannot use up memory)
    func download(id: String, maxSize: Int) async throws -> Data {
        var components = URLComponents(string: "https://www.googleapis.com/drive/v3/files/\(id)")!
        components.queryItems = [URLQueryItem(name: "alt", value: "media")]
        let data = try await sendForData(URLRequest(url: components.url!))
        guard data.count <= maxSize else { throw DriveError.badResponse }
        return data
    }

    /// Create `name` in the folder, or replace the contents of `existing` (the ID of the file Wherebook already made there)
    func upload(_ data: Data, name: String, mimeType: String, folder: String, replacing existing: String?) async throws {
        if let existing {
            var request = URLRequest(
                url: URL(string: "https://www.googleapis.com/upload/drive/v3/files/\(existing)?uploadType=media&fields=id")!
            )
            request.httpMethod = "PATCH"
            request.setValue(mimeType, forHTTPHeaderField: "Content-Type")
            request.httpBody = data
            let _: File = try await send(request)
        } else {
            let boundary = "wherebook-\(UUID().uuidString)"
            var request = URLRequest(
                url: URL(string: "https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart&fields=id")!
            )
            request.httpMethod = "POST"
            request.setValue("multipart/related; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            let metadata = try JSONSerialization.data(withJSONObject: [
                "name": name, "mimeType": mimeType, "parents": [folder],
            ])
            request.httpBody = Self.multipartBody(metadata: metadata, data: data, mimeType: mimeType, boundary: boundary)
            let _: File = try await send(request)
        }
    }

    // MARK: - Plumbing

    /// Send with the access token; on 401, refresh the token once and try again
    private func send<T: Decodable>(_ request: URLRequest) async throws -> T {
        let data = try await sendForData(request)
        guard let value = try? JSONDecoder().decode(T.self, from: data) else { throw DriveError.badResponse }
        return value
    }

    /// The same, returning the response body as it is
    private func sendForData(_ request: URLRequest) async throws -> Data {
        var request = request
        for attempt in 0..<2 {
            request.setValue("Bearer \(try await auth.validAccessToken(session: session))", forHTTPHeaderField: "Authorization")
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 401, attempt == 0 {
                auth.invalidateAccessToken()
                continue
            }
            guard (200..<300).contains(status) else {
                let message = (try? JSONDecoder().decode(ErrorBody.self, from: data))?.error.message ?? ""
                throw DriveError.http(status, message)
            }
            return data
        }
        throw GoogleAuth.AuthError.signedOut
    }

    /// Escape a value for a single-quoted string in a Drive query
    nonisolated static func escape(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
    }

    nonisolated static func multipartBody(metadata: Data, data: Data, mimeType: String, boundary: String) -> Data {
        var body = Data()
        body.append(Data("--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".utf8))
        body.append(metadata)
        body.append(Data("\r\n--\(boundary)\r\nContent-Type: \(mimeType)\r\n\r\n".utf8))
        body.append(data)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return body
    }
}
