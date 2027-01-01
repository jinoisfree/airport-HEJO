import Foundation

// 세 목록(프로젝트·프로젝트별 주제·주제별 메시지)의 로더를 `PluginClient`에 묶는 편의 생성자.
// 처음 요청은 커서 없이: 프로젝트는 가장 오래된 쪽, 주제는 가장 최신 쪽, 메시지는 가장 최신(맨 끝) 쪽이다(계약 7절).

extension PageLoader where Item == Project {
    /// 프로젝트 목록(만든 순서 오름차순). 스크롤을 내리면 `loadBelow`로 이어 받는다.
    public static func projects(
        client: PluginClient,
        configuration: PageLoaderConfiguration = PageLoaderConfiguration(pageSize: ContractConstants.projectsLimitDefault)
    ) -> PageLoader<Project> {
        PageLoader(configuration: configuration) { request in
            try await client.projects(limit: request.limit, before: request.before, after: request.after)
        }
    }
}

extension PageLoader where Item == Topic {
    /// 프로젝트의 주제 목록(편명 내림차순, 최신이 위). 스크롤을 내리면 `loadBelow`로 오래된 주제를 이어 받는다.
    public static func topics(
        client: PluginClient, projectID: String, filter: TopicFilter = .all, includeArchived: Bool = false,
        configuration: PageLoaderConfiguration = PageLoaderConfiguration(
            pageSize: ContractConstants.topicsLimitDefault, countSyncDelay: .milliseconds(500))
    ) -> PageLoader<Topic> {
        PageLoader(configuration: configuration) { request in
            try await client.topics(
                projectID: projectID, limit: request.limit, before: request.before, after: request.after,
                filter: filter, includeArchived: includeArchived)
        }
    }
}

extension PageLoader where Item == Message {
    /// 주제의 메시지 목록(`seq` 오름차순, 최신이 아래). 처음은 가장 최신 페이지이고 위로 스크롤하면 `loadAbove`로 과거를 이어 받는다.
    public static func messages(
        client: PluginClient, topicID: String,
        configuration: PageLoaderConfiguration = PageLoaderConfiguration(pageSize: ContractConstants.messagesLimitDefault),
        replyClock: ReplyReadClock = .live
    ) -> PageLoader<Message> {
        var clock = replyClock
        clock.topic = client.core.baseURL.absoluteString + "/" + topicID
        return PageLoader(configuration: configuration, replyClock: clock) { request in
            try await client.messages(topicID: topicID, limit: request.limit, before: request.before, after: request.after)
        }
    }
}
