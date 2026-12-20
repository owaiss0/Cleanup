const folders = Array.from(document.querySelectorAll('.preview-list input'));
const summary = document.querySelector('#selection-summary');

for (const folder of folders) {
  folder.addEventListener('change', () => {
    const selected = folders.filter((item) => item.checked);
    const size = selected.reduce((total, item) => total + Number(item.dataset.size), 0);
    summary.textContent = `${selected.length} selected · ${size} MB`;
  });
}

const copy = document.querySelector('.copy-button');
const commands = document.querySelector('#build-commands');
const status = document.querySelector('#copy-status');

if (navigator.clipboard?.writeText) {
  copy.hidden = false;
  copy.addEventListener('click', async () => {
    try {
      await navigator.clipboard.writeText(commands.textContent);
      copy.textContent = 'Copied';
      status.textContent = 'Build commands copied.';
    } catch {
      const range = document.createRange();
      range.selectNodeContents(commands);
      window.getSelection()?.removeAllRanges();
      window.getSelection()?.addRange(range);
      copy.textContent = 'Commands selected';
      status.textContent = 'Copy the selected commands with Command-C.';
    }
  });
}
