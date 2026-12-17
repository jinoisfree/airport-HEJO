-- head-delegation 롤백 준비(handoff.md 6절 롤백 절차 3번).
-- Hermes(플러그인)를 멈추고 DB를 복사해 둔 뒤에만 실행한다. 여러 번 실행해도 결과가 같다.
-- 옛 코드는 head_relay를 모르고 failed 전달을 원래 사용자 글로 다시 실행하므로, done이 아닌 보고 전달을 남기지 않는다.
BEGIN IMMEDIATE;
UPDATE messages SET state = 'cancelled', completed_at = COALESCE(completed_at, strftime('%Y-%m-%dT%H:%M:%SZ', 'now'))
 WHERE state = 'streaming'
   AND id IN (SELECT reply_message_id FROM deliveries WHERE head_relay IS NOT NULL AND reply_message_id IS NOT NULL);
UPDATE deliveries SET state = 'done', finished_at = COALESCE(finished_at, strftime('%Y-%m-%dT%H:%M:%SZ', 'now'))
 WHERE head_relay IS NOT NULL AND state != 'done';
UPDATE head_delegations SET state = 'skipped' WHERE state IN ('sent', 'reporting');
COMMIT;
