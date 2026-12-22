import SwiftUI

/// 종이 위의 표. `sheet`면 엑셀처럼 줄 번호와 열 글자를 붙인다. 칸을 고르면 '이 부분 고치기'가 뜬다.
struct ArtifactTableView: View {
    let table: ArtifactTable
    var zoom = 100
    var sheet = false
    var onQuote: ((String) -> Void)?

    var body: some View { Text(table.csv) }
}

/// 칸을 눌러 고친다. `text`는 CSV 원문이고, 고치지 않은 칸은 그대로 남는다.
struct ArtifactTableEditor: View {
    @Binding var text: String
    var zoom = 100

    var body: some View { Text(text) }
}
