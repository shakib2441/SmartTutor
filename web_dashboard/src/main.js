import './styles.scss';

const API_BASE_URL = (import.meta.env.VITE_API_BASE_URL || '').replace(/\/+$/, '');
const TOKEN_KEY = 'smarttutor.dashboard.token';
const PAGE_SIZE = 10;

const state = {
  token: sessionStorage.getItem(TOKEN_KEY),
  user: null,
  activeView: 'overview',
  tutorPage: 1,
  tutorPages: 1,
  pdfUrl: null,
};

const loginScreen = document.querySelector('#login-screen');
const dashboardShell = document.querySelector('#dashboard-shell');
const loginForm = document.querySelector('#login-form');
const loginMessage = document.querySelector('#login-message');
const view = document.querySelector('#view');
const pageTitle = document.querySelector('#page-title');
const pdfDialog = document.querySelector('#pdf-dialog');
const pdfFrame = document.querySelector('#pdf-frame');

async function apiRequest(path, { method = 'GET', body, authenticated = true } = {}) {
  const headers = { Accept: 'application/json' };
  if (body !== undefined) headers['Content-Type'] = 'application/json';
  if (authenticated && state.token) headers.Authorization = `Bearer ${state.token}`;

  const response = await fetch(`${API_BASE_URL}${path}`, {
    method,
    headers,
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const payload = await response.json().catch(() => ({}));

  if (!response.ok) {
    if (response.status === 401 && authenticated) {
      clearSession();
      showLogin(payload.message || 'Your session has expired. Please sign in again.');
    }
    throw new Error(payload.message || `Request failed (${response.status})`);
  }
  return payload;
}

function clearSession() {
  sessionStorage.removeItem(TOKEN_KEY);
  state.token = null;
  state.user = null;
}

function setLoginMessage(message = '') {
  loginMessage.textContent = message;
  loginMessage.hidden = !message;
}

function showLogin(message = '') {
  dashboardShell.hidden = true;
  loginScreen.hidden = false;
  setLoginMessage(message);
}

function showDashboard() {
  loginScreen.hidden = true;
  dashboardShell.hidden = false;
  const name = state.user.full_name || state.user.username || 'SmartTutor member';
  document.querySelector('#user-name').textContent = name;
  document.querySelector('#user-role').textContent = state.user.role;
  document.querySelector('#user-avatar').textContent = name.trim().charAt(0).toUpperCase() || 'S';
  renderActiveView();
}

function escapeHtml(value) {
  return String(value ?? '').replace(/[&<>"']/g, (character) => ({
    '&': '&amp;',
    '<': '&lt;',
    '>': '&gt;',
    '"': '&quot;',
    "'": '&#39;',
  })[character]);
}

function formatCurrency(value) {
  if (value == null || value === '') return '—';
  return `৳${Number(value).toLocaleString('en-BD')}`;
}

function formatDate(value) {
  if (!value) return '—';
  const date = new Date(value);
  return Number.isNaN(date.getTime())
    ? '—'
    : new Intl.DateTimeFormat(undefined, { dateStyle: 'medium' }).format(date);
}

function setLoading(message = 'Loading live SmartTutor data…') {
  view.innerHTML = `<section class="loading-card"><span class="spinner" aria-hidden="true"></span><p>${escapeHtml(message)}</p></section>`;
}

function renderError(message, retryView = state.activeView) {
  view.innerHTML = `
    <section class="empty-card">
      <span class="empty-card__icon" aria-hidden="true">!</span>
      <h2>Could not load this section</h2>
      <p>${escapeHtml(message)}</p>
      <button class="button button--primary" type="button" data-retry="${escapeHtml(retryView)}">Try again</button>
    </section>`;
  view.querySelector('[data-retry]')?.addEventListener('click', renderActiveView);
}

async function login(event) {
  event.preventDefault();
  const submitButton = loginForm.querySelector('button[type="submit"]');
  const formData = new FormData(loginForm);
  submitButton.disabled = true;
  submitButton.textContent = 'Signing in…';
  setLoginMessage('');

  try {
    const result = await apiRequest('/api/auth/login', {
      method: 'POST',
      authenticated: false,
      body: {
        identifier: String(formData.get('identifier') || '').trim(),
        password: String(formData.get('password') || ''),
      },
    });
    state.token = result.token;
    sessionStorage.setItem(TOKEN_KEY, state.token);
    state.user = (await apiRequest('/api/auth/me')).user;
    if (!['student', 'tutor'].includes(state.user.role)) {
      clearSession();
      throw new Error('This dashboard supports Student and Tutor accounts only.');
    }
    state.activeView = 'overview';
    showDashboard();
  } catch (error) {
    showLogin(error.message);
  } finally {
    submitButton.disabled = false;
    submitButton.textContent = 'Sign in';
  }
}

async function restoreSession() {
  if (!state.token) return showLogin();
  try {
    state.user = (await apiRequest('/api/auth/me')).user;
    if (!['student', 'tutor'].includes(state.user.role)) {
      clearSession();
      return showLogin('This dashboard supports Student and Tutor accounts only.');
    }
    showDashboard();
  } catch (error) {
    showLogin(error.message);
  }
}

async function renderActiveView() {
  const titles = {
    overview: 'Overview',
    tutors: 'Tutors',
    students: 'Students',
    reports: 'PDF Reports',
  };
  pageTitle.textContent = titles[state.activeView];
  document.querySelectorAll('.nav__item').forEach((button) => {
    const active = button.dataset.view === state.activeView;
    button.classList.toggle('is-active', active);
    if (active) button.setAttribute('aria-current', 'page');
    else button.removeAttribute('aria-current');
  });

  if (state.activeView === 'overview') return renderOverview();
  if (state.activeView === 'tutors') return renderTutors();
  if (state.activeView === 'students') return renderStudents();
  if (state.activeView === 'reports') return renderReports();
}

async function renderOverview() {
  setLoading();
  try {
    const [tutorResult, bookingResult] = await Promise.all([
      apiRequest('/api/tutors?available_only=false&page=1&limit=1', { authenticated: false }),
      apiRequest('/api/bookings/my'),
    ]);
    const bookingCount = Array.isArray(bookingResult.bookings) ? bookingResult.bookings.length : 0;
    const tutorCount = tutorResult.pagination?.total ?? 0;
    const studentCount = state.user.role === 'student' ? 1 : 0;
    view.innerHTML = `
      <section class="welcome">
        <div>
          <p class="eyebrow">ACCOUNT OVERVIEW</p>
          <h1>Good to see you, ${escapeHtml(state.user.full_name || state.user.username)}.</h1>
          <p class="welcome__copy">Your dashboard is connected to SmartTutor's live API.</p>
        </div>
        <span class="welcome__mark" aria-hidden="true">S</span>
      </section>
      <section class="stat-grid" aria-label="Account summary">
        ${statCard('Tutor profiles', tutorCount, 'Available through tutor search')}
        ${statCard('Student records', studentCount, 'Only your own record is visible')}
        ${statCard('My bookings', bookingCount, 'Bookings linked to your account')}
      </section>
      <section class="panel overview-panel">
        <div class="panel__heading">
          <div><p class="eyebrow">QUICK ACCESS</p><h2>Workspace sections</h2></div>
          <span class="status-chip"><span></span> Live API</span>
        </div>
        <div class="quick-grid">
          ${quickLink('tutors', '◇', 'Browse tutors', 'View current tutor listings')}
          ${quickLink('students', '○', 'Student record', 'See the data available to your account')}
          ${quickLink('reports', '▤', 'PDF reports', 'Preview or download your reports')}
        </div>
      </section>`;
    view.querySelectorAll('[data-go]').forEach((button) => {
      button.addEventListener('click', () => navigate(button.dataset.go));
    });
  } catch (error) {
    renderError(error.message);
  }
}

function statCard(label, value, note) {
  return `<article class="stat-card"><span class="stat-card__label">${escapeHtml(label)}</span><strong>${escapeHtml(value)}</strong><span class="stat-card__note">${escapeHtml(note)}</span></article>`;
}

function quickLink(viewName, icon, title, description) {
  return `<button class="quick-link" type="button" data-go="${viewName}">
    <span class="quick-link__icon" aria-hidden="true">${icon}</span>
    <span><strong>${title}</strong><small>${description}</small></span><span class="quick-link__arrow" aria-hidden="true">→</span>
  </button>`;
}

function navigate(viewName) {
  state.activeView = viewName;
  renderActiveView();
}

async function renderTutors() {
  setLoading();
  try {
    const result = await apiRequest(
      `/api/tutors?available_only=false&page=${state.tutorPage}&limit=${PAGE_SIZE}`,
      { authenticated: false },
    );
    state.tutorPages = result.pagination?.totalPages ?? 1;
    const tutors = Array.isArray(result.tutors) ? result.tutors : [];
    view.innerHTML = `
      <section class="section-heading">
        <div><p class="eyebrow">LIVE DIRECTORY</p><h1>Tutor profiles</h1>
          <p>Listings returned by the existing SmartTutor tutor search API.</p></div>
        <span class="count-pill">${escapeHtml(result.pagination?.total ?? tutors.length)} profiles</span>
      </section>
      <section class="panel table-panel">
        ${tutors.length ? tutorTable(tutors) : emptyMessage('No tutor profiles were found.')}
        <div class="pagination">
          <span>Page ${state.tutorPage} of ${Math.max(1, state.tutorPages)}</span>
          <div>
            <button class="button button--quiet" type="button" data-page="prev" ${state.tutorPage <= 1 ? 'disabled' : ''}>Previous</button>
            <button class="button button--quiet" type="button" data-page="next" ${state.tutorPage >= state.tutorPages ? 'disabled' : ''}>Next</button>
          </div>
        </div>
      </section>`;
    view.querySelector('[data-page="prev"]')?.addEventListener('click', () => {
      state.tutorPage -= 1;
      renderTutors();
    });
    view.querySelector('[data-page="next"]')?.addEventListener('click', () => {
      state.tutorPage += 1;
      renderTutors();
    });
  } catch (error) {
    renderError(error.message);
  }
}

function tutorTable(tutors) {
  return `<div class="table-wrap"><table>
    <thead><tr><th>Tutor</th><th>Subject</th><th>Class level</th><th>Location</th><th>Monthly fee</th><th>Status</th></tr></thead>
    <tbody>${tutors.map((tutor) => `<tr>
      <td><strong>${escapeHtml(tutor.name)}</strong></td>
      <td>${escapeHtml(tutor.subject)}</td>
      <td>${escapeHtml(tutor.class_level)}</td>
      <td>${escapeHtml(tutor.location)}</td>
      <td>${escapeHtml(formatCurrency(tutor.monthly_fee))}</td>
      <td><span class="availability ${tutor.is_available ? 'availability--yes' : 'availability--no'}">${tutor.is_available ? 'Available' : 'Unavailable'}</span></td>
    </tr>`).join('')}</tbody>
  </table></div>`;
}

async function renderStudents() {
  setLoading();
  if (state.user.role !== 'student') {
    view.innerHTML = `
      <section class="section-heading"><div><p class="eyebrow">PRIVATE ACCOUNT DATA</p><h1>Student records</h1>
        <p>Student information is not available to Tutor accounts.</p></div></section>
      <section class="empty-card empty-card--wide">
        <span class="empty-card__icon" aria-hidden="true">◇</span>
        <h2>No student directory access</h2>
        <p>The existing API has no admin/student-directory endpoint. This dashboard does not expose other users' personal information.</p>
      </section>`;
    return;
  }

  try {
    const result = await apiRequest('/api/auth/me');
    const student = result.user;
    view.innerHTML = `
      <section class="section-heading"><div><p class="eyebrow">YOUR ACCOUNT ONLY</p><h1>Student record</h1>
        <p>Only your own student profile is available through the existing API.</p></div>
        <span class="count-pill">1 record</span></section>
      <section class="panel table-panel">
        <div class="table-wrap"><table>
          <thead><tr><th>Name</th><th>Email</th><th>Username</th><th>Registered</th></tr></thead>
          <tbody><tr>
            <td><strong>${escapeHtml(student.full_name)}</strong></td>
            <td>${escapeHtml(student.email)}</td>
            <td>${escapeHtml(student.username || '—')}</td>
            <td>${escapeHtml(formatDate(student.created_at))}</td>
          </tr></tbody>
        </table></div>
      </section>`;
  } catch (error) {
    renderError(error.message);
  }
}

function emptyMessage(message) {
  return `<div class="table-empty"><p>${escapeHtml(message)}</p></div>`;
}

function reportDefinitions() {
  const reports = [
    { title: 'Tutor Report', detail: 'Tutor profile details and availability.', url: '/api/reports/tutors.pdf' },
    { title: 'Booking Report', detail: 'Bookings associated with your account.', url: '/api/reports/bookings.pdf' },
    { title: 'Monthly Booking Summary', detail: 'Your bookings grouped by month and status.', url: '/api/reports/bookings/monthly-summary.pdf' },
  ];
  if (state.user.role === 'student') {
    reports.splice(1, 0, {
      title: 'Student Report',
      detail: 'A report containing only your own student profile.',
      url: '/api/reports/students/me.pdf',
    });
  }
  return reports;
}

function renderReports() {
  const reports = reportDefinitions();
  view.innerHTML = `
    <section class="section-heading"><div><p class="eyebrow">YOUR DATA, AS A PDF</p><h1>Reports</h1>
      <p>Reports use the existing authenticated endpoints and respect your account role.</p></div>
      <span class="status-chip"><span></span> Secure session</span></section>
    <section class="report-grid">
      ${reports.map((report, index) => `<article class="report-card">
        <span class="report-card__icon" aria-hidden="true">${['◇', '▤', '◷', '▦'][index]}</span>
        <p class="eyebrow">SMARTTUTOR REPORT</p>
        <h2>${escapeHtml(report.title)}</h2>
        <p>${escapeHtml(report.detail)}</p>
        <div class="report-card__actions">
          <button class="button button--primary" type="button" data-report="${index}" data-action="preview">Preview</button>
          <button class="button button--quiet" type="button" data-report="${index}" data-action="download">Download</button>
        </div>
      </article>`).join('')}
    </section>
    <p id="report-message" class="notice" role="status" hidden></p>`;

  view.querySelectorAll('[data-report]').forEach((button) => {
    button.addEventListener('click', () => handleReportAction(
      reports[Number(button.dataset.report)],
      button.dataset.action,
    ));
  });
}

async function handleReportAction(report, action) {
  const message = view.querySelector('#report-message');
  view.querySelectorAll('[data-report]').forEach((button) => { button.disabled = true; });
  message.hidden = false;
  message.className = 'notice notice--info';
  message.textContent = `Generating ${report.title}…`;
  try {
    const response = await fetch(`${API_BASE_URL}${report.url}`, {
      headers: { Accept: 'application/pdf', Authorization: `Bearer ${state.token}` },
    });
    if (!response.ok) {
      const payload = await response.json().catch(() => ({}));
      if (response.status === 401) {
        clearSession();
        showLogin(payload.message || 'Your session has expired. Please sign in again.');
      }
      throw new Error(payload.message || `Report request failed (${response.status})`);
    }
    const blob = await response.blob();
    if (blob.type && !blob.type.includes('application/pdf')) {
      throw new Error('The server did not return a PDF document.');
    }
    const url = URL.createObjectURL(blob);
    if (action === 'preview') openPdfPreview(url, report.title);
    else {
      const link = document.createElement('a');
      link.href = url;
      link.download = `${report.title.toLowerCase().replace(/[^a-z0-9]+/g, '-')}.pdf`;
      document.body.append(link);
      link.click();
      link.remove();
      URL.revokeObjectURL(url);
      message.textContent = `${report.title} downloaded.`;
      message.className = 'notice notice--success';
    }
  } catch (error) {
    message.textContent = error.message;
    message.className = 'notice notice--error';
  } finally {
    view.querySelectorAll('[data-report]').forEach((button) => { button.disabled = false; });
  }
}

function openPdfPreview(url, title) {
  releasePdfUrl();
  state.pdfUrl = url;
  document.querySelector('#pdf-title').textContent = title;
  pdfFrame.src = url;
  pdfDialog.showModal();
}

function releasePdfUrl() {
  pdfFrame.removeAttribute('src');
  if (state.pdfUrl) URL.revokeObjectURL(state.pdfUrl);
  state.pdfUrl = null;
}

loginForm.addEventListener('submit', login);
document.querySelector('#main-nav').addEventListener('click', (event) => {
  const button = event.target.closest('[data-view]');
  if (!button) return;
  state.tutorPage = 1;
  navigate(button.dataset.view);
});
document.querySelector('#sign-out').addEventListener('click', () => {
  clearSession();
  showLogin();
});
document.querySelector('#close-pdf').addEventListener('click', () => pdfDialog.close());
pdfDialog.addEventListener('close', releasePdfUrl);
pdfDialog.addEventListener('click', (event) => {
  if (event.target === pdfDialog) pdfDialog.close();
});

restoreSession();
