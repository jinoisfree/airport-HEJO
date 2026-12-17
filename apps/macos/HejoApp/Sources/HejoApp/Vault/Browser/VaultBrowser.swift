/// 탭과 문서를 고정해 비밀을 전달하는 공개 경로가 없어 안내만 제공한다.
enum VaultBrowser {
    static let fillUnavailableReason =
        "HEJO Vault는 Ego Lite에서 자동 입력을 지원하지 않습니다.\n"
        + "같은 주소를 여러 탭에서 열거나 새로 고침하면 "
        + "탭의 현재 문서를 확인할 수 없습니다."
}
