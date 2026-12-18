// ego-browser nodejs 표준 입력. 이름, 결과 표지와 크기 제한은 호출자가 전달한다.
async function preview() {
  const matches = (await listTaskSpaces()).filter(s => s.name === spaceName);
  if (matches.length !== 1 || matches[0].ownership !== "agent") return;

  const task = await useTaskSpace(spaceName);
  if (task.name !== spaceName || task.ownership !== "agent" || task.spaceId !== matches[0].id) return;
  const tabs = (await task.tabs()).filter(tab => tab.label === "p1");
  if (tabs.length !== 1 || tabs[0].openedBy !== "agent") return;
  const page = tabs[0].page;
  if (page.spaceId !== task.spaceId || page.label !== "p1" || page.openedBy !== "agent") return;

  // page.screenshot은 임시 파일을 쓰므로 CDP로 보이는 영역만 받는다.
  const { data } = await page.cdp("Page.captureScreenshot", {
    format: "jpeg", quality: 55, captureBeyondViewport: false,
  });
  // 촬영 중에 사용자가 제어를 넘겨받거나 공간을 닫았으면 결과를 버린다.
  const current = (await listTaskSpaces()).find(s => s.id === task.spaceId);
  if (typeof data === "string" && data.length <= maxLength
      && current?.name === spaceName && current.ownership === "agent" && task.ownership === "agent") {
    console.log(marker + data);
  }
}

await preview();
