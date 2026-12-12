// ============================================================================
// Import parse-helper tests (Day 22) — PURE functions, no DB / no R2, so they
// always run (no self-skip needed) and stay deterministic.
// ============================================================================
const test = require('node:test');
const assert = require('node:assert/strict');

const parse = require('../src/services/importParse');

test('decodeBytes — utf8 passthrough + windows-1252 decode', () => {
  assert.equal(parse.decodeBytes(Buffer.from('Naam,Phone', 'utf8'), 'UTF-8'), 'Naam,Phone');
  // 0xE9 is 'é' in windows-1252 (would be garbage if read as utf8).
  assert.equal(
    parse.decodeBytes(Buffer.from([0x4a, 0x6f, 0x73, 0xe9]), 'windows-1252'),
    'José'
  );
});

test('parseCsv — headers + rows, quoted comma field', () => {
  const csv = 'Name,Phone,City\nRavi,9876543210,"Pune, MH"\nSita,9988776655,Delhi\n';
  const { headers, rows } = parse.parseCsv(csv);
  assert.deepEqual(headers, ['Name', 'Phone', 'City']);
  assert.equal(rows.length, 2);
  assert.deepEqual(rows[0], ['Ravi', '9876543210', 'Pune, MH']);
});

test('suggestMapping — Naam→name, Mobile No→phone, Email Id→email; unknown skipped', () => {
  const m = parse.suggestMapping(['Naam', 'Mobile No', 'Email Id', 'Random Col']);
  assert.equal(m['Naam'], 'name');
  assert.equal(m['Mobile No'], 'phone');
  assert.equal(m['Email Id'], 'email');
  assert.equal(m['Random Col'], undefined);
});

test('detectDateFormat — a day part > 12 forces DD/MM', () => {
  assert.equal(parse.detectDateFormat(['25/03/2024', '01/04/2024']).format, 'DMY');
});

test('detectDateFormat — a second part > 12 forces MM/DD', () => {
  assert.equal(parse.detectDateFormat(['03/25/2024', '04/01/2024']).format, 'MDY');
});

test('detectDateFormat — ISO is unambiguous', () => {
  assert.equal(parse.detectDateFormat(['2024-03-25', '2024-04-01']).format, 'ISO');
});

test('detectDateFormat — all parts ≤ 12 → ambiguous (must ASK)', () => {
  const d = parse.detectDateFormat(['03/04/2024', '05/06/2024']);
  assert.equal(d.format, 'ambiguous');
  assert.equal(d.sample, '03/04/2024');
});

test('detectDateFormat — a non-date column returns null', () => {
  assert.equal(parse.detectDateFormat(['Ravi', 'Sita', '']), null);
});

test('cleanIndianNumber — strips lakh/Western grouping commas', () => {
  assert.equal(parse.cleanIndianNumber('1,00,000'), 100000);
  assert.equal(parse.cleanIndianNumber('100,000'), 100000);
  assert.equal(parse.cleanIndianNumber('  2500 '), 2500);
  assert.equal(parse.cleanIndianNumber('abc'), null);
});

test('analyzeDateColumns — flags only the date column, with its format', () => {
  const headers = ['Name', 'DOB'];
  const rows = [['Ravi', '25/03/1990'], ['Sita', '01/04/1992']];
  const cols = parse.analyzeDateColumns(headers, rows);
  assert.equal(cols.length, 1);
  assert.equal(cols[0].header, 'DOB');
  assert.equal(cols[0].format, 'DMY');
});

test('parseExcel — reads headers + rows from a real generated .xlsx', async () => {
  const ExcelJS = require('exceljs');
  const wb = new ExcelJS.Workbook();
  const ws = wb.addWorksheet('Employees');
  ws.addRow(['Code', 'Employee Name', 'Mobile No', 'Gender']);
  ws.addRow([153, 'Aarzoo', '9988988852', 'Female']);
  ws.addRow([154, 'Amit', '6280898471', 'Male']);
  const buffer = Buffer.from(await wb.xlsx.writeBuffer());

  const { headers, rows } = await parse.parseExcel(buffer);
  assert.deepEqual(headers, ['Code', 'Employee Name', 'Mobile No', 'Gender']);
  assert.equal(rows.length, 2);
  assert.deepEqual(rows[0], ['153', 'Aarzoo', '9988988852', 'Female']);
});

test('parseFile — routes a real .xlsx (by magic bytes) to the Excel parser', async () => {
  const ExcelJS = require('exceljs');
  const wb = new ExcelJS.Workbook();
  const ws = wb.addWorksheet('Sheet1');
  ws.addRow(['Name', 'Phone']);
  ws.addRow(['Ravi', '9876543210']);
  const buffer = Buffer.from(await wb.xlsx.writeBuffer());

  // No filename + no content-type → must still detect Excel from the PK zip header.
  const { headers, rows } = await parse.parseFile({ buffer, encoding: 'windows-1252' });
  assert.deepEqual(headers, ['Name', 'Phone']);
  assert.deepEqual(rows[0], ['Ravi', '9876543210']);
});

test('parseFile — CSV dispatch with encoding', async () => {
  const buffer = Buffer.from('Name,City\nRavi,Pune\n', 'utf8');
  const { headers, rows } = await parse.parseFile({
    buffer,
    encoding: 'UTF-8',
    fileName: 'leads.csv',
  });
  assert.deepEqual(headers, ['Name', 'City']);
  assert.deepEqual(rows[0], ['Ravi', 'Pune']);
});
