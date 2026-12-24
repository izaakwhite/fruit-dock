// Everything on the page works without this file. It adds three conveniences:
// scroll reveals, a copy button, and a spoken description of the hero demo.

const still = matchMedia('(prefers-reduced-motion: reduce)').matches;

if (!still && 'IntersectionObserver' in window) {
  const observer = new IntersectionObserver((entries) => {
    for (const entry of entries) {
      if (!entry.isIntersecting) continue;
      entry.target.classList.remove('is-waiting');
      observer.unobserve(entry.target);
    }
  }, { rootMargin: '0px 0px -6% 0px' });

  for (const element of document.querySelectorAll('[data-reveal]')) {
    // Only what is still below the fold, so nothing already on screen blinks.
    if (element.getBoundingClientRect().top < innerHeight) continue;
    element.classList.add('reveals', 'is-waiting');
    observer.observe(element);
  }
}

const status = document.querySelector('#demo-status');
for (const input of document.querySelectorAll('input[name="system-dock"]')) {
  input.addEventListener('change', () => {
    const [here, there] = input.value === '1' ? ['1', '2'] : ['2', '1'];
    status.textContent =
      `The macOS Dock is on display ${here}. fruit-dock is on display ${there}.`;
  });
}

// The displays are labels, so they work without a script. Letting the browser
// handle the click also focuses the radio button and scrolls the page to it,
// which pulls the picture out from under the pointer.
for (const display of document.querySelectorAll('.display')) {
  display.addEventListener('click', (event) => {
    event.preventDefault();
    const input = document.getElementById(display.htmlFor);
    if (input.checked) return;
    input.checked = true;
    input.dispatchEvent(new Event('change'));
  });
}

const copyButton = document.querySelector('#copy');
if (navigator.clipboard) {
  const label = copyButton.textContent;
  let reset;
  copyButton.hidden = false;
  copyButton.addEventListener('click', async () => {
    try {
      await navigator.clipboard.writeText(
        document.querySelector('#commands').textContent.trim() + '\n');
      copyButton.textContent = 'Copied';
    } catch {
      copyButton.textContent = 'Copy failed';
    }
    clearTimeout(reset);
    reset = setTimeout(() => { copyButton.textContent = label; }, 2000);
  });
}
