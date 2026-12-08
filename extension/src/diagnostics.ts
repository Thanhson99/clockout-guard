const output = document.querySelector<HTMLPreElement>('#report')!;
const button = document.querySelector<HTMLButtonElement>('#test')!;

async function show() {
  const { bridgeCheck } = await chrome.storage.session.get('bridgeCheck');
  output.textContent = bridgeCheck ? JSON.stringify(bridgeCheck, null, 2) : 'Chưa có kết quả kiểm tra.';
}

button.addEventListener('click', () => {
  button.disabled = true;
  output.textContent = 'Đang kiểm tra…';
  void (async () => {
    try {
      if (await chrome.runtime.sendMessage('clockout-test-connection') !== true) throw new Error();
      await show();
    } catch {
      output.textContent = 'Service worker chưa phản hồi.';
    } finally {
      button.disabled = false;
    }
  })();
});
void show().catch(() => { output.textContent = 'Chưa đọc được kết quả kiểm tra.'; });
