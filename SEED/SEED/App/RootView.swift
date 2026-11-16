import SwiftUI
import JurinKit

/// 앱 최상위 — 탭 구조. 배우기·복기 탭은 해당 마일스톤에서 추가된다.
struct RootView: View {
    @Bindable var session: MarketSession
    let store: SeedStore
    @Environment(\.scenePhase) private var scenePhase

    @State private var selectedTab = 0
    @State private var purchases = PurchaseStore()

    // 스플래시는 시스템 런치 화면(바이올렛 락업)이 전담한다 — 인앱 오버레이를 겹치면
    // 런치 화면 캐시가 어긋난 기기에서 '흰 화면 → 바이올렛 반짝'이 생긴다 (실기기 확인).

    var body: some View {
        Group {
            if store.progress.onboardingDone || (Self.capture != nil && Self.capture != "onboarding") {
                mainTabs
            } else {
                OnboardingView(store: store)
                    .readableColumn()
                    .onAppear { Analytics.log(.onboardingStart) }
            }
        }
        .onAppear {
            Analytics.log(.sessionStart)
            Analytics.logDayOpenIfNeeded()
        }
        .task {
            // 첫 실행(재설치) 직후: CloudKit 임포트가 수 초 뒤 도착하므로 몇 차례 재확인
            for delay in [8, 20, 45] {
                try? await Task.sleep(for: .seconds(delay))
                store.refreshAfterRemoteImport()
                // 복원된 시장 상태가 합류했으면 세션(원장·엔진)을 다시 구성 —
                // 없으면 매매 기록만 보이고 현금은 초기값으로 남는다
                session.adoptRemoteStateIfNeeded()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            // 백그라운드 저장 + 복귀 시 경과분 따라잡기 (§9.2 catch-up)
            session.handleScenePhase(active: phase == .active)
            // 알림 갱신은 활성화 시에만 — 서스펜드 순간의 XPC 호출은 크래시를 부른다
            if phase == .active {
                // iCloud 복원분(늦게 도착)을 화면에 합류시키고 중복 레코드를 정리
                store.refreshAfterRemoteImport()
                session.adoptRemoteStateIfNeeded()
                SeedNotifications.rescheduleIfAuthorized(
                    weeklyTradeCount: store.weeklyTradeCount(),
                    dailyDoneToday: store.isLessonDone(DailyMarket.id()))
            }
        }
    }

    private var mainTabs: some View {
        TabView(selection: $selectedTab) {
            TradingView(session: session, store: store)
                .readableColumn()
                .tabItem { Label("시장", systemImage: "chart.bar.fill") }
                .tag(0)
            LessonListView(store: store)
                .readableColumn()
                .tabItem { Label("배우기", systemImage: "book.fill") }
                .tag(1)
            ReviewReportView(store: store, session: session)
                .readableColumn()
                .tabItem { Label("복기", systemImage: "text.magnifyingglass") }
                .tag(2)
            PortfolioView(session: session, store: store)
                .readableColumn()
                .tabItem { Label("내 주식", systemImage: "briefcase.fill") }
                .tag(3)
        }
        .tint(SeedTheme.textPrimary)
        .environment(purchases)
        .modifier(CaptureHook(session: session, store: store, purchases: purchases, selectedTab: $selectedTab))
        .onOpenURL { url in
            // 위젯 딥링크: seed://daily → 배우기 탭 + 오늘의 장
            guard url.scheme == "seed", url.host() == "daily" else { return }
            selectedTab = 1
            // 콜드 런치에서는 배우기 탭 콘텐츠가 아직 생성 전이라 동기 post가 유실된다 —
            // pending 플래그를 함께 남겨 탭의 onAppear가 소비하게 한다 (웜 상태는 post가 즉시 처리)
            DeepLinkRelay.pendingDailyMarket = true
            NotificationCenter.default.post(name: .seedOpenDailyMarket, object: nil)
        }
    }
}

extension RootView {
    // 임시(Duo 캡처 전용, 확인 후 삭제): SEED_CAPTURE 환경변수로 탭·시트 직행
    static var capture: String? {
        #if DEBUG
        ProcessInfo.processInfo.environment["SEED_CAPTURE"]
        #else
        nil
        #endif
    }
}

private struct CaptureHook: ViewModifier {
    let session: MarketSession
    let store: SeedStore
    let purchases: PurchaseStore
    @Binding var selectedTab: Int

    private func on(_ name: String) -> Binding<Bool> { .constant(RootView.capture == name) }

    func body(content: Content) -> some View {
        content
            .onAppear {
                if let c = RootView.capture, c.hasPrefix("tab"), let n = Int(c.dropFirst(3)) { selectedTab = n }
            }
            .sheet(isPresented: on("order")) { OrderSheet(session: session, side: .buy) { _, _, _ in } }
            .sheet(isPresented: on("paywall")) { TrackPaywallSheet(purchases: purchases, source: "capture") }
            .sheet(isPresented: on("refill")) { RefillSheet(purchases: purchases, source: "capture") }
            .sheet(isPresented: on("promise")) { SeasonPromiseSheet(store: store) }
            .sheet(isPresented: on("why")) { WhySyntheticSheet().presentationDetents([.height(500)]) }
            .fullScreenCover(isPresented: on("chart")) { FullScreenChartView(session: session, store: store) }
    }
}

/// 콜드 런치 딥링크 릴레이 — 알림 구독 전에 도착한 딥링크의 유실 대비
@MainActor
enum DeepLinkRelay {
    static var pendingDailyMarket = false

    static func consumePendingDailyMarket() -> Bool {
        defer { pendingDailyMarket = false }
        return pendingDailyMarket
    }
}

extension Notification.Name {
    /// 위젯 딥링크가 오늘의 장을 열라고 알릴 때
    static let seedOpenDailyMarket = Notification.Name("seed.openDailyMarket")
}
