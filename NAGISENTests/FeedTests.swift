import Supabase
import UIKit
import XCTest
@testable import NAGISEN

final class FeedTests: XCTestCase {

    // MARK: - Usernames

    func testUsernamesFollowTheDatabaseRule() {
        XCTAssertTrue(FeedRules.isValidUsername("khalil"))
        XCTAssertTrue(FeedRules.isValidUsername("run_2026"))
        XCTAssertTrue(FeedRules.isValidUsername("k"), "one character is enough")
        XCTAssertTrue(FeedRules.isValidUsername("khalil.daoudi"), "periods are allowed")
        XCTAssertTrue(FeedRules.isValidUsername(String(repeating: "a", count: 30)))
        XCTAssertFalse(FeedRules.isValidUsername(String(repeating: "a", count: 31)), "too long")
        XCTAssertFalse(FeedRules.isValidUsername(""), "empty")
        XCTAssertTrue(FeedRules.isValidUsername("Khalil_D"), "capitals are allowed")
        XCTAssertFalse(FeedRules.isValidUsername("kha lil"), "space")
        XCTAssertFalse(FeedRules.isValidUsername("khalil!"), "symbol")
        XCTAssertTrue(FeedRules.isValidUsername("nagisén"), "accented letters are allowed")
        XCTAssertFalse(FeedRules.isValidUsername("run🔥"), "emoji")
    }

    func testUsernamesAreTrimmedBeforeChecking() {
        XCTAssertEqual(FeedRules.normalizedUsername("  Khalil_D "), "Khalil_D", "trimmed, capitals kept")
    }

    @MainActor
    func testACancelledLoadIsNotReportedAsAnError() {
        XCTAssertNil(FeedService.describe(CancellationError(), doing: "load the feed"))
        XCTAssertNil(FeedService.describe(URLError(.cancelled), doing: "load the feed"))
        XCTAssertEqual(FeedService.describe(URLError(.notConnectedToInternet), doing: "load the feed"),
                       "You're offline. Couldn't load the feed.")
    }

    @MainActor
    func testARefusedUsernameSaysWhyAndOtherErrorsKeepTheirWording() {
        func text(_ error: any Error) -> String? { FeedService.describeUsername(error, doing: "save the username") }
        XCTAssertEqual(text(PostgrestError(code: "23514", message: "check")),
                       "Use 1 to 30 letters, numbers, periods or underscores.")
        XCTAssertEqual(text(PostgrestError(code: "23505", message: "duplicate")), "That username is taken. Try another.")
        XCTAssertEqual(text(PostgrestError(code: "42501", message: "denied")), "Couldn't save the username. denied")
        XCTAssertEqual(text(URLError(.notConnectedToInternet)), "You're offline. Couldn't save the username.")
        XCTAssertNil(text(CancellationError()))
    }

    func testTheMediaFolderMatchesTheLowercaseIDTheStoragePolicyChecks() {
        let id = UUID(uuidString: "1B9D6BCD-BBFD-4B2D-9B5D-AB8DFBBD4BED")!
        XCTAssertEqual(FeedRules.mediaFolder(for: id), "1b9d6bcd-bbfd-4b2d-9b5d-ab8dfbbd4bed")
    }

    // MARK: - Decoding rows

    private func decode(_ json: String) throws -> FeedPost {
        try PostgrestClient.Configuration.jsonDecoder.decode(FeedPost.self, from: Data(json.utf8))
    }

    func testAPhotoPostRowDecodesWithItsAuthor() throws {
        let post = try decode("""
        {"id": "9b1deb4d-3b7d-4bad-9bdd-2b0d7b3dcb6d", "author_id": "1b9d6bcd-bbfd-4b2d-9b5d-ab8dfbbd4bed",
         "body": "Leg day", "media_path": "1b9d6bcd/abc.jpg", "media_kind": "photo",
         "created_at": "2026-10-31T09:15:00.123456+00:00", "profiles": {"username": "khalil"}}
        """)
        XCTAssertEqual(post.body, "Leg day")
        XCTAssertEqual(post.mediaKind, .photo)
        XCTAssertEqual(post.mediaPath, "1b9d6bcd/abc.jpg")
        XCTAssertEqual(post.username, "khalil")
    }

    func testAPushTokenIsSentAsLowercaseHex() {
        XCTAssertEqual(FeedPush.hex(Data([0x0a, 0xff, 0x00, 0x7b])), "0aff007b")
    }

    func testAPinnedPostCarriesItsPinTime() throws {
        let post = try decode("""
        {"id": "9b1deb4d-3b7d-4bad-9bdd-2b0d7b3dcb6d", "author_id": "1b9d6bcd-bbfd-4b2d-9b5d-ab8dfbbd4bed",
         "body": "Welcome", "created_at": "2026-10-31T09:15:00+00:00", "pinned_at": "2026-10-31T10:00:00+00:00",
         "profiles": {"username": "Khalil"}}
        """)
        XCTAssertNotNil(post.pinnedAt)
        XCTAssertNil(try decode("""
        {"id": "9b1deb4d-3b7d-4bad-9bdd-2b0d7b3dcb6d", "author_id": "1b9d6bcd-bbfd-4b2d-9b5d-ab8dfbbd4bed",
         "body": "Hi", "created_at": "2026-10-31T09:15:00+00:00", "profiles": {"username": "sara"}}
        """).pinnedAt, "unpinned posts have no pin time")
    }

    func testATextPostRowHasNoMedia() throws {
        let post = try decode("""
        {"id": "9b1deb4d-3b7d-4bad-9bdd-2b0d7b3dcb6d", "author_id": "1b9d6bcd-bbfd-4b2d-9b5d-ab8dfbbd4bed",
         "body": "Rest day", "media_path": null, "media_kind": null,
         "created_at": "2026-10-31T09:15:00+00:00", "profiles": {"username": "khalil"}}
        """)
        XCTAssertNil(post.mediaKind)
        XCTAssertNil(post.mediaPath)
    }

    func testAMissingAuthorFallsBackToMember() throws {
        let post = try decode("""
        {"id": "9b1deb4d-3b7d-4bad-9bdd-2b0d7b3dcb6d", "author_id": "1b9d6bcd-bbfd-4b2d-9b5d-ab8dfbbd4bed",
         "body": "", "media_path": "x/y.mp4", "media_kind": "video",
         "created_at": "2026-10-31T09:15:00+00:00", "profiles": null}
        """)
        XCTAssertEqual(post.username, "member")
        XCTAssertEqual(post.mediaKind, .video)
    }

    func testAPostCarriesItsCommentCount() throws {
        let post = try decode("""
        {"id": "9b1deb4d-3b7d-4bad-9bdd-2b0d7b3dcb6d", "author_id": "1b9d6bcd-bbfd-4b2d-9b5d-ab8dfbbd4bed",
         "body": "Leg day", "media_path": null, "media_kind": null,
         "created_at": "2026-10-31T09:15:00+00:00", "profiles": {"username": "khalil"},
         "comments": [{"count": 3}]}
        """)
        XCTAssertEqual(post.commentCount, 3)
    }

    func testAPostWithoutCountShowsNoComments() throws {
        let post = try decode("""
        {"id": "9b1deb4d-3b7d-4bad-9bdd-2b0d7b3dcb6d", "author_id": "1b9d6bcd-bbfd-4b2d-9b5d-ab8dfbbd4bed",
         "body": "Rest day", "created_at": "2026-10-31T09:15:00+00:00", "profiles": {"username": "khalil"}}
        """)
        XCTAssertEqual(post.commentCount, 0)
    }

    func testACommentRowDecodesWithItsAuthor() throws {
        let comment = try PostgrestClient.Configuration.jsonDecoder.decode(FeedComment.self, from: Data("""
        {"id": "3f2504e0-4f89-41d3-9a0c-0305e82c3301", "post_id": "9b1deb4d-3b7d-4bad-9bdd-2b0d7b3dcb6d",
         "author_id": "1b9d6bcd-bbfd-4b2d-9b5d-ab8dfbbd4bed", "body": "Strong work",
         "created_at": "2026-10-31T10:00:00.5+00:00", "profiles": {"username": "sara_runs"}}
        """.utf8))
        XCTAssertEqual(comment.body, "Strong work")
        XCTAssertEqual(comment.username, "sara_runs")
        XCTAssertEqual(comment.postID, UUID(uuidString: "9b1deb4d-3b7d-4bad-9bdd-2b0d7b3dcb6d"))
    }

    func testAPostCarriesItsAuthorsPictureBorderAndBio() throws {
        let post = try decode("""
        {"id": "9b1deb4d-3b7d-4bad-9bdd-2b0d7b3dcb6d", "author_id": "1b9d6bcd-bbfd-4b2d-9b5d-ab8dfbbd4bed",
         "body": "Leg day", "created_at": "2026-10-31T09:15:00+00:00",
         "profiles": {"username": "khalil", "avatar_path": "1b9d6bcd/avatar-x.jpg", "border_tier": 5, "bio": "Lifting slowly"}}
        """)
        XCTAssertEqual(post.author.avatarPath, "1b9d6bcd/avatar-x.jpg")
        XCTAssertEqual(post.author.borderTier, .silver)
        XCTAssertEqual(post.author.bio, "Lifting slowly")
        XCTAssertEqual(post.author.id, post.authorID)
    }

    func testAnUnknownBorderFromTheServerShowsNoBorder() throws {
        let post = try decode("""
        {"id": "9b1deb4d-3b7d-4bad-9bdd-2b0d7b3dcb6d", "author_id": "1b9d6bcd-bbfd-4b2d-9b5d-ab8dfbbd4bed",
         "body": "x", "created_at": "2026-10-31T09:15:00+00:00",
         "profiles": {"username": "khalil", "avatar_path": null, "border_tier": 40, "bio": null}}
        """)
        XCTAssertEqual(post.author.borderTier, .none)
        XCTAssertEqual(post.author.bio, "")
    }

    func testAGrantedBorderIsReadWithTheProfile() throws {
        let post = try decode("""
        {"id": "9b1deb4d-3b7d-4bad-9bdd-2b0d7b3dcb6d", "author_id": "1b9d6bcd-bbfd-4b2d-9b5d-ab8dfbbd4bed",
         "body": "x", "created_at": "2026-10-31T09:15:00+00:00",
         "profiles": {"username": "khalil", "avatar_path": null, "border_tier": 2, "bio": "", "special_border": "enji"}}
        """)
        XCTAssertEqual(post.author.special, .enji)
        XCTAssertEqual(post.author.borderTier, .hinoki, "the earned border is still known")
    }

    func testAnUnknownGrantedBorderIsIgnored() throws {
        let post = try decode("""
        {"id": "9b1deb4d-3b7d-4bad-9bdd-2b0d7b3dcb6d", "author_id": "1b9d6bcd-bbfd-4b2d-9b5d-ab8dfbbd4bed",
         "body": "x", "created_at": "2026-10-31T09:15:00+00:00",
         "profiles": {"username": "someone", "special_border": "rainbow"}}
        """)
        XCTAssertNil(post.author.special)
    }

    func testLikesAndYourOwnLikeComeWithThePost() throws {
        let post = try decode("""
        {"id": "9b1deb4d-3b7d-4bad-9bdd-2b0d7b3dcb6d", "author_id": "1b9d6bcd-bbfd-4b2d-9b5d-ab8dfbbd4bed",
         "body": "Leg day", "created_at": "2026-10-31T09:15:00+00:00", "profiles": {"username": "khalil"},
         "media_path": "x/v.mp4", "media_kind": "video", "poster_path": "x/v-poster.jpg",
         "comments": [{"count": 2}], "likes": [{"count": 5}],
         "mine": [{"member_id": "3f2504e0-4f89-41d3-9a0c-0305e82c3301"}]}
        """)
        XCTAssertEqual(post.likeCount, 5)
        XCTAssertTrue(post.likedByMe)
        XCTAssertEqual(post.commentCount, 2)
        XCTAssertEqual(post.posterPath, "x/v-poster.jpg")
    }

    func testAPostYouHaventLikedSaysSo() throws {
        let post = try decode("""
        {"id": "9b1deb4d-3b7d-4bad-9bdd-2b0d7b3dcb6d", "author_id": "1b9d6bcd-bbfd-4b2d-9b5d-ab8dfbbd4bed",
         "body": "x", "created_at": "2026-10-31T09:15:00+00:00", "likes": [{"count": 3}], "mine": []}
        """)
        XCTAssertEqual(post.likeCount, 3)
        XCTAssertFalse(post.likedByMe)
    }

    // MARK: - Activity

    private func member(_ name: String) -> FeedMember {
        FeedMember(id: UUID(), username: name, avatarPath: nil, borderTier: .none, bio: "")
    }

    func testActivityMergesCommentsAndMarksNewestFirst() throws {
        let comment = try PostgrestClient.Configuration.jsonDecoder.decode(FeedComment.self, from: Data("""
        {"id": "3f2504e0-4f89-41d3-9a0c-0305e82c3301", "post_id": "9b1deb4d-3b7d-4bad-9bdd-2b0d7b3dcb6d",
         "author_id": "1b9d6bcd-bbfd-4b2d-9b5d-ab8dfbbd4bed", "body": "Strong",
         "created_at": "2026-10-31T10:00:00+00:00", "profiles": {"username": "sara"}}
        """.utf8))
        let older = FeedActivity(id: "a", member: member("omar"), postID: UUID(),
                                 date: comment.createdAt.addingTimeInterval(-60), kind: .like)
        let newer = FeedActivity(id: "b", member: member("lina"), postID: UUID(),
                                 date: comment.createdAt.addingTimeInterval(60), kind: .like)
        let merged = FeedActivity.merged(comments: [comment], others: [older, newer])
        XCTAssertEqual(merged.map { $0.member.username }, ["lina", "sara", "omar"])
        XCTAssertEqual(merged[1].kind, FeedActivity.Kind.comment("Strong"))
    }

    func testOnlyActivityAfterTheLastVisitIsNew() {
        let now = Date()
        let items = [FeedActivity(id: "a", member: member("sara"), postID: UUID(), date: now, kind: .like)]
        XCTAssertTrue(FeedActivity.hasNew(items, since: nil))
        XCTAssertTrue(FeedActivity.hasNew(items, since: now.addingTimeInterval(-1)))
        XCTAssertFalse(FeedActivity.hasNew(items, since: now))
        XCTAssertFalse(FeedActivity.hasNew([], since: nil))
    }

    // MARK: - Stories

    func testYourStoriesComeFirstThenUnseenThenSeen() {
        let me = UUID(), seenFriend = UUID(), newFriend = UUID()
        let base = Date(timeIntervalSince1970: 1_790_000_000)
        let old = FeedStory(authorID: seenFriend, createdAt: base.addingTimeInterval(300), username: "seen")
        let fresh = FeedStory(authorID: newFriend, createdAt: base, username: "fresh")
        let mine = FeedStory(authorID: me, createdAt: base.addingTimeInterval(-100), username: "me")
        let groups = StoryGroup.grouped([old, fresh, mine], me: me, seen: [old.id])
        XCTAssertEqual(groups.map(\.member.username), ["me", "fresh", "seen"])
    }

    func testPlaybackStartsAtTheFirstUnseenStory() {
        let author = UUID(), base = Date(timeIntervalSince1970: 1_790_000_000)
        let first = FeedStory(authorID: author, createdAt: base)
        let second = FeedStory(authorID: author, createdAt: base.addingTimeInterval(60))
        let group = StoryGroup.grouped([second, first], me: nil, seen: [first.id])[0]
        XCTAssertEqual(group.stories.map(\.id), [first.id, second.id], "oldest first")
        XCTAssertEqual(group.startIndex([first.id]), 1)
        XCTAssertEqual(group.startIndex([first.id, second.id]), 0, "all seen replays from the start")
        XCTAssertFalse(group.hasUnseen([first.id, second.id]))
    }

    // MARK: - Feed shape

    func testPhotosKeepTheirShapeWithinFeedLimits() {
        XCTAssertEqual(PostMedia.feedAspectRatio(width: 1000, height: 1000), 1)
        XCTAssertEqual(PostMedia.feedAspectRatio(width: 900, height: 1600), 9.0 / 16.0, "a story-shaped card shows whole")
        XCTAssertEqual(PostMedia.feedAspectRatio(width: 1000, height: 3000), 9.0 / 16.0, "taller ones stop at 9:16")
        XCTAssertEqual(PostMedia.feedAspectRatio(width: 1600, height: 900), 16.0 / 9.0, "a wide card shows whole")
        XCTAssertEqual(PostMedia.feedAspectRatio(width: 4000, height: 1000), 3, "wider ones stop at 3:1")
        XCTAssertEqual(PostMedia.feedAspectRatio(width: 0, height: 0), 0.8)
    }

    // MARK: - Media limits

    func testVideosUpToAMinuteAreAccepted() throws {
        XCTAssertNoThrow(try PostMedia.checkDuration(30))
        XCTAssertNoThrow(try PostMedia.checkDuration(60.3))
        XCTAssertThrowsError(try PostMedia.checkDuration(75)) { error in
            XCTAssertEqual(error as? PostMediaError, .videoTooLong(seconds: 75))
        }
    }

    func testFilesOverFiftyMegabytesAreRefused() {
        XCTAssertNoThrow(try PostMedia.checkSize(50 * 1024 * 1024))
        XCTAssertThrowsError(try PostMedia.checkSize(50 * 1024 * 1024 + 1))
    }

    func testLargePhotosShrinkToTheLongEdgeLimit() {
        XCTAssertEqual(PostMedia.scaledSize(CGSize(width: 4032, height: 3024)), CGSize(width: 2048, height: 1536))
        XCTAssertEqual(PostMedia.scaledSize(CGSize(width: 3024, height: 4032)), CGSize(width: 1536, height: 2048))
    }

    func testSmallPhotosKeepTheirSize() {
        XCTAssertEqual(PostMedia.scaledSize(CGSize(width: 1200, height: 800)), CGSize(width: 1200, height: 800))
    }

    func testAPhotoBecomesAJPEGFileWithinTheLimit() throws {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 3000, height: 1000)).image { context in
            UIColor.orange.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 3000, height: 1000))
        }
        let attachment = try PostMedia.photo(from: try XCTUnwrap(image.pngData()))
        defer { try? FileManager.default.removeItem(at: attachment.fileURL) }
        XCTAssertEqual(attachment.kind, .photo)
        XCTAssertEqual(attachment.contentType, "image/jpeg")
        let saved = try XCTUnwrap(UIImage(contentsOfFile: attachment.fileURL.path))
        XCTAssertEqual(max(saved.size.width, saved.size.height), 2048)
    }

    func testAvatarsAreTheCenteredSquare() {
        XCTAssertEqual(PostMedia.centerSquare(of: CGSize(width: 4000, height: 3000)),
                       CGRect(x: 500, y: 0, width: 3000, height: 3000))
        XCTAssertEqual(PostMedia.centerSquare(of: CGSize(width: 900, height: 1600)),
                       CGRect(x: 0, y: 350, width: 900, height: 900))
    }

    func testAnAvatarIsA512PixelSquareJPEG() throws {
        let photo = UIGraphicsImageRenderer(size: CGSize(width: 3000, height: 2000)).image { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 3000, height: 2000))
        }
        let jpeg = try PostMedia.avatar(from: try XCTUnwrap(photo.pngData()))
        let avatar = try XCTUnwrap(UIImage(data: jpeg))
        XCTAssertEqual(avatar.size.width * avatar.scale, 512)
        XCTAssertEqual(avatar.size.height * avatar.scale, 512)
    }

    func testAnUnreadableFileIsReportedNotGuessed() {
        XCTAssertThrowsError(try PostMedia.photo(from: Data("not an image".utf8))) { error in
            XCTAssertEqual(error as? PostMediaError, .unreadable)
        }
    }

    // MARK: - Configuration

    @MainActor
    func testAMissingSupabaseConfigLeavesFeedNotConfigured() {
        // The test bundle has no SupabaseURL key, like a build without Config/Secrets.xcconfig.
        XCTAssertEqual(FeedService(bundle: Bundle(for: FeedTests.self)).state, .notConfigured)
    }
}
