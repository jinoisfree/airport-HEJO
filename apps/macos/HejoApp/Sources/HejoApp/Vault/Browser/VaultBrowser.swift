/// 탭과 문서를 고정해 비밀을 전달하는 공개 경로가 없어 안내만 제공한다.
enum VaultBrowser {
    static let fillUnavailableReason =
        "HEJO Vault는 Ego Lite에서 자동 입력을 지원하지 않습니다.\n"
        + "같은 주소를 여러 탭에서 열거나 새로 고침하면 승인한 문서와 달라질 수 있습니다. "
        + "입력 시점에 탭의 현재 문서와 출처를 확인하면서 비밀을 안전하게 전달할 수 없습니다."
}
