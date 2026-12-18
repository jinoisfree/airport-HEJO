import Foundation
import Testing

@testable import HejoCore

struct ModelRouteTests {
    @Test("GET /models에서 구독 경로가 참으로 명시된 모델만 추천 대상이다")
    func subscriptionRoute() throws {
        let json = """
        {"agent":"atlas","current":{"provider":"d","id":"4"},"models":[
            {"provider":"a","provider_name":"A","id":"1","label":"A","context_window":100,"subscription_route":true},
            {"provider":"b","provider_name":"B","id":"2","label":"B","context_window":null,"subscription_route":false},
            {"provider":"c","provider_name":"C","id":"3","label":"C","context_window":null,"subscription_route":null},
            {"provider":"d","provider_name":"D","id":"4","label":"D","context_window":null}
        ]}
        """
        let list = try JSONDecoder().decode(ModelList.self, from: Data(json.utf8))
        #expect(list.models.map(\.subscriptionRoute) == [true, false, false, false])
        #expect(list.current == ModelRef(provider: "d", id: "4"))
    }
}
