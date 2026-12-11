import Foundation

/// `message.activity`를 직원 답 `Message`에 합치는 순수 규칙(계약 11절).
public enum ActivityMerge {
    /// 같은 `id`의 활동이 있으면 그 자리에서 바꾸고(순서 유지), 없으면 끝에 더한다.
    /// 더한 뒤 `ContractConstants.activitiesMax`(50)개를 넘으면 앞쪽(오래된 것)을 버리고 `activitiesTruncated`를 `true`로 한다.
    /// 한 번 `true`가 되면 되돌리지 않는다.
    public static func merging(_ activity: Activity, into message: inout Message) {
        if let index = message.activities.firstIndex(where: { $0.id == activity.id }) {
            message.activities[index] = activity
            return
        }
        message.activities.append(activity)
        let overflow = message.activities.count - ContractConstants.activitiesMax
        if overflow > 0 {
            message.activities.removeFirst(overflow)
            message.activitiesTruncated = true
        }
    }
}
