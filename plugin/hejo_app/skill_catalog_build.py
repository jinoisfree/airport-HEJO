"""공개 스킬 목록을 받아 `skill_catalog.db`를 만드는 별도 프로세스(표준 라이브러리만). P1 갈래가 채운다.

부르는 규약: `python -I skill_catalog_build.py --url <주소> --allow <scheme://호스트[:포트]>… --out <파일>`
종료 코드 0 성공, 3 받기 실패, 4 자료가 맞지 않음, 5 다른 만들기가 도는 중, 6 시간 초과.
"""
