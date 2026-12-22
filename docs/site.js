const folders = Array.from(document.querySelectorAll('.preview-list input[type="checkbox"]'));
const summary = document.querySelector('#selection-summary');

if (summary) {
  const updateSummary = () => {
    const selected = folders.filter((item) => item.checked);
    const size = selected.reduce((total, item) => total + Number(item.dataset.size), 0);
    summary.textContent = `${selected.length} selected · ${size} MB`;
  };

  for (const folder of folders) {
    folder.addEventListener('change', updateSummary);
  }
  window.addEventListener('pageshow', updateSummary);
  updateSummary();
}

for (const block of document.querySelectorAll('[data-copy-block]')) {
  const copy = block.querySelector('.copy-button');
  const commands = block.querySelector('code');
  const status = block.querySelector('[role="status"]');
  if (!copy || !commands || !status) continue;

  const label = copy.textContent;
  copy.hidden = false;
  copy.addEventListener('click', async () => {
    copy.textContent = label;
    status.textContent = '';
    try {
      await navigator.clipboard.writeText(commands.textContent);
      copy.textContent = 'Copied';
      status.textContent = 'Copied to clipboard.';
    } catch {
      const selection = window.getSelection();
      if (!selection) {
        status.textContent = 'Select the command text to copy it.';
        return;
      }
      const range = document.createRange();
      range.selectNodeContents(commands);
      selection.removeAllRanges();
      selection.addRange(range);
      copy.textContent = 'Selected';
      status.textContent = 'Press Command-C to copy the selected text.';
    }
  });
}
