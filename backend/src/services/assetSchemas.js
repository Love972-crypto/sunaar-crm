'use strict';

const crypto = require('node:crypto');
const { z } = require('zod');

const FIELD_TYPES = Object.freeze([
  'short_text', 'long_text', 'integer', 'decimal', 'currency_inr', 'boolean',
  'date', 'datetime', 'single_select', 'multi_select', 'image', 'private_document',
]);
const FIELD_SCOPES = Object.freeze([
  'asset_details', 'issue_handover', 'return_inspection', 'incident_replacement',
]);
const TRACKING_MODES = Object.freeze(['serialized', 'quantity']);
const RETURN_POLICIES = Object.freeze(['required', 'optional', 'non_returnable']);
const ACKNOWLEDGEMENT_POLICIES = Object.freeze(['required', 'optional', 'not_required']);
const VISIBILITIES = Object.freeze([
  'admin_only', 'manager_admin', 'assigned_employee_manager_admin',
]);
const CONDITION_OPERATORS = Object.freeze([
  'equals', 'not_equals', 'contains', 'is_set', 'greater_than',
  'greater_than_or_equal', 'less_than', 'less_than_or_equal',
]);
const UNIQUE_SCOPES = Object.freeze(['asset_type', 'company']);
const FILE_FIELD_TYPES = new Set(['image', 'private_document']);
const SELECT_FIELD_TYPES = new Set(['single_select', 'multi_select']);
const TEXT_FIELD_TYPES = new Set(['short_text', 'long_text']);
const NUMERIC_FIELD_TYPES = new Set(['integer', 'decimal', 'currency_inr']);
const COMPARABLE_FIELD_TYPES = new Set([
  'integer', 'decimal', 'currency_inr', 'date', 'datetime',
]);
const UNIQUE_FIELD_TYPES = new Set([
  'short_text', 'integer', 'decimal', 'currency_inr', 'date', 'datetime', 'single_select',
]);
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

const SCOPE_ALIASES = Object.freeze({
  asset: 'asset_details',
  issue: 'issue_handover',
  return: 'return_inspection',
  incident: 'incident_replacement',
});
const VISIBILITY_RANK = Object.freeze({
  assigned_employee_manager_admin: 0,
  manager_admin: 1,
  admin_only: 2,
});

class AssetSchemaError extends Error {
  constructor(status, code, details) {
    super(code);
    this.name = 'AssetSchemaError';
    this.status = status;
    this.code = code;
    if (details !== undefined) this.details = details;
  }
}

function fail(status, code, details) {
  throw new AssetSchemaError(status, code, details);
}

function canonicalScope(scope) {
  return SCOPE_ALIASES[scope] || scope;
}

function slugify(value, max = 60) {
  return String(value || '')
    .normalize('NFKD')
    .toLowerCase()
    .trim()
    .replace(/[^a-z0-9]+/g, '_')
    .replace(/^_+|_+$/g, '')
    .slice(0, max) || 'field';
}

const conditionSchema = z.object({
  field_id: z.string().uuid(),
  operator: z.enum(CONDITION_OPERATORS),
  value: z.any().optional(),
}).strict();

const conditionGroupSchema = z.object({
  combinator: z.enum(['all', 'any']).default('all'),
  conditions: z.array(conditionSchema).min(1).max(20),
}).strict();

const conditionalRuleSchema = z.object({
  show_when: conditionGroupSchema.optional(),
  require_when: conditionGroupSchema.optional(),
}).strict().refine((value) => value.show_when || value.require_when, {
  message: 'show_when or require_when is required',
});

const validationSchema = z.object({
  required: z.boolean().optional(),
  default_value: z.any().optional(),
  min_value: z.union([z.number(), z.string()]).optional(),
  max_value: z.union([z.number(), z.string()]).optional(),
  decimal_precision: z.number().int().min(0).max(10).optional(),
  min_length: z.number().int().min(0).max(100000).optional(),
  max_length: z.number().int().min(1).max(100000).optional(),
  format: z.enum(['letters', 'alphanumeric', 'email', 'phone', 'url']).optional(),
  unique_scope: z.enum(UNIQUE_SCOPES).optional(),
  min_choices: z.number().int().min(0).max(100).optional(),
  max_choices: z.number().int().min(1).max(100).optional(),
  file_types: z.array(z.string().trim().min(1).max(120)).min(1).max(30).optional(),
  max_file_size_mb: z.number().positive().max(100).optional(),
  max_files: z.number().int().min(1).max(20).optional(),
}).strict();

const optionInputSchema = z.object({
  stable_option_id: z.string().uuid().optional(),
  option_key: z.string().regex(/^[a-z0-9][a-z0-9_-]{0,59}$/).optional(),
  label: z.string().trim().min(1).max(120),
  sort_order: z.number().int().min(0).max(9999).optional(),
  is_active: z.boolean().optional(),
}).strict();

const fieldInputSchema = z.object({
  stable_field_id: z.string().uuid().optional(),
  field_key: z.string().regex(/^[a-z][a-z0-9_]{0,59}$/).optional(),
  scope: z.string().transform(canonicalScope).pipe(z.enum(FIELD_SCOPES)),
  field_type: z.enum(FIELD_TYPES),
  label: z.string().trim().min(1).max(120),
  help_text: z.string().trim().max(500).nullable().optional(),
  placeholder: z.string().trim().max(160).nullable().optional(),
  validation: validationSchema.optional(),
  visibility: z.enum(VISIBILITIES).optional(),
  conditional_rule: conditionalRuleSchema.nullable().optional(),
  employee_input: z.boolean().optional(),
  is_active: z.boolean().optional(),
  sort_order: z.number().int().min(0).max(9999).optional(),
  show_in_list: z.boolean().optional(),
  is_filterable: z.boolean().optional(),
  is_searchable: z.boolean().optional(),
  is_exportable: z.boolean().optional(),
  options: z.array(optionInputSchema).max(100).optional(),
}).strict();

const typeBasicsSchema = z.object({
  name: z.string().trim().min(1).max(120),
  type_code: z.string().trim().toUpperCase().regex(/^[A-Z][A-Z0-9_]{0,39}$/),
  tracking_mode: z.enum(TRACKING_MODES),
  return_policy: z.enum(RETURN_POLICIES),
  code_prefix: z.string().trim().toUpperCase().regex(/^[A-Z0-9][A-Z0-9_-]{0,15}$/),
  acknowledgement_policy: z.enum(ACKNOWLEDGEMENT_POLICIES).optional(),
}).strict();

function opt(label, optionKey) {
  return { label, option_key: optionKey || slugify(label).replace(/_/g, '-') };
}

function lifecycleFields() {
  return [
    {
      field_key: 'condition_at_issue', label: 'Condition at issue',
      scope: 'issue_handover', field_type: 'single_select', employee_input: false,
      validation: { required: true },
      options: [opt('New'), opt('Good'), opt('Fair')],
    },
    {
      field_key: 'handover_notes', label: 'Handover notes', scope: 'issue_handover',
      field_type: 'long_text', visibility: 'assigned_employee_manager_admin',
      validation: { max_length: 2000 },
    },
    {
      field_key: 'condition_at_return', label: 'Condition at return',
      scope: 'return_inspection', field_type: 'single_select',
      validation: { required: true },
      options: [opt('Good'), opt('Damaged'), opt('Not working'), opt('Lost')],
    },
    {
      field_key: 'return_notes', label: 'Return notes', scope: 'return_inspection',
      field_type: 'long_text', employee_input: true,
      visibility: 'assigned_employee_manager_admin', validation: { max_length: 2000 },
    },
    {
      field_key: 'incident_type', label: 'Incident type',
      scope: 'incident_replacement', field_type: 'single_select', employee_input: true,
      visibility: 'assigned_employee_manager_admin', validation: { required: true },
      options: [opt('Damaged'), opt('Lost'), opt('Stolen'), opt('Wear and tear'), opt('Other')],
    },
    {
      field_key: 'incident_description', label: 'Incident description',
      scope: 'incident_replacement', field_type: 'long_text', employee_input: true,
      visibility: 'assigned_employee_manager_admin',
      validation: { required: true, min_length: 5, max_length: 3000 },
    },
    {
      field_key: 'incident_evidence', label: 'Evidence',
      scope: 'incident_replacement', field_type: 'image', employee_input: true,
      visibility: 'assigned_employee_manager_admin',
      validation: { file_types: ['image/jpeg', 'image/png', 'image/webp'], max_files: 5, max_file_size_mb: 10 },
    },
  ];
}

const STARTER_TEMPLATES = Object.freeze({
  laptop: {
    key: 'laptop', name: 'Laptop', type_code: 'LAPTOP', code_prefix: 'LAP',
    tracking_mode: 'serialized', return_policy: 'required', acknowledgement_policy: 'required',
    fields: [
      { field_key: 'brand', label: 'Brand', scope: 'asset_details', field_type: 'short_text', validation: { required: true, max_length: 80 }, show_in_list: true, is_filterable: true },
      { field_key: 'model', label: 'Model', scope: 'asset_details', field_type: 'short_text', validation: { required: true, max_length: 120 }, show_in_list: true, is_searchable: true },
      { field_key: 'serial_number', label: 'Serial number', scope: 'asset_details', field_type: 'short_text', validation: { required: true, unique_scope: 'company', format: 'alphanumeric' }, is_searchable: true },
      { field_key: 'processor', label: 'Processor', scope: 'asset_details', field_type: 'short_text' },
      { field_key: 'memory_gb', label: 'Memory (GB)', scope: 'asset_details', field_type: 'integer', validation: { min_value: 1, max_value: 1024 } },
      { field_key: 'storage', label: 'Storage', scope: 'asset_details', field_type: 'short_text' },
      ...lifecycleFields(),
    ],
  },
  desktop: {
    key: 'desktop', name: 'Desktop', type_code: 'DESKTOP', code_prefix: 'DSK',
    tracking_mode: 'serialized', return_policy: 'required', acknowledgement_policy: 'required',
    fields: [
      { field_key: 'brand', label: 'Brand', scope: 'asset_details', field_type: 'short_text', validation: { required: true }, show_in_list: true },
      { field_key: 'model', label: 'Model', scope: 'asset_details', field_type: 'short_text', validation: { required: true }, show_in_list: true },
      { field_key: 'serial_number', label: 'Serial number', scope: 'asset_details', field_type: 'short_text', validation: { required: true, unique_scope: 'company', format: 'alphanumeric' }, is_searchable: true },
      { field_key: 'configuration', label: 'Configuration', scope: 'asset_details', field_type: 'long_text', validation: { max_length: 1000 } },
      ...lifecycleFields(),
    ],
  },
  mobile: {
    key: 'mobile', name: 'Mobile', type_code: 'MOBILE', code_prefix: 'MOB',
    tracking_mode: 'serialized', return_policy: 'required', acknowledgement_policy: 'required',
    fields: [
      { field_key: 'brand', label: 'Brand', scope: 'asset_details', field_type: 'short_text', validation: { required: true }, show_in_list: true },
      { field_key: 'model', label: 'Model', scope: 'asset_details', field_type: 'short_text', validation: { required: true }, show_in_list: true },
      { field_key: 'imei', label: 'IMEI', scope: 'asset_details', field_type: 'short_text', validation: { required: true, unique_scope: 'company', format: 'alphanumeric', min_length: 14, max_length: 17 }, is_searchable: true },
      { field_key: 'phone_number', label: 'Company phone number', scope: 'asset_details', field_type: 'short_text', validation: { format: 'phone', unique_scope: 'company' } },
      ...lifecycleFields(),
    ],
  },
  sim: {
    key: 'sim', name: 'SIM', type_code: 'SIM', code_prefix: 'SIM',
    tracking_mode: 'serialized', return_policy: 'required', acknowledgement_policy: 'required',
    fields: [
      { field_key: 'mobile_number', label: 'Mobile number', scope: 'asset_details', field_type: 'short_text', validation: { required: true, format: 'phone', unique_scope: 'company' }, show_in_list: true, is_searchable: true },
      { field_key: 'provider', label: 'Provider', scope: 'asset_details', field_type: 'single_select', validation: { required: true }, options: [opt('Airtel'), opt('Jio'), opt('Vi'), opt('BSNL'), opt('Other')] },
      { field_key: 'sim_serial', label: 'SIM serial', scope: 'asset_details', field_type: 'short_text', validation: { unique_scope: 'company', format: 'alphanumeric' } },
      ...lifecycleFields(),
    ],
  },
  access_card: {
    key: 'access_card', name: 'Access Card', type_code: 'ACCESS_CARD', code_prefix: 'CARD',
    tracking_mode: 'serialized', return_policy: 'required', acknowledgement_policy: 'required',
    fields: [
      { field_key: 'card_number', label: 'Card number', scope: 'asset_details', field_type: 'short_text', validation: { required: true, unique_scope: 'company', format: 'alphanumeric' }, show_in_list: true, is_searchable: true },
      { field_key: 'access_level', label: 'Access level', scope: 'issue_handover', field_type: 'single_select', validation: { required: true }, options: [opt('General'), opt('Restricted'), opt('Administrator')] },
      ...lifecycleFields(),
    ],
  },
  uniform_ppe: {
    key: 'uniform_ppe', name: 'Uniform / PPE', type_code: 'UNIFORM_PPE', code_prefix: 'PPE',
    tracking_mode: 'quantity', return_policy: 'optional', acknowledgement_policy: 'required',
    fields: [
      { field_key: 'item', label: 'Item', scope: 'asset_details', field_type: 'short_text', validation: { required: true }, show_in_list: true, is_filterable: true },
      { field_key: 'size', label: 'Size', scope: 'asset_details', field_type: 'single_select', validation: { required: true }, options: [opt('XS'), opt('S'), opt('M'), opt('L'), opt('XL'), opt('XXL'), opt('Custom')] },
      { field_key: 'replacement_reason', label: 'Replacement reason', scope: 'incident_replacement', field_type: 'single_select', employee_input: true, visibility: 'assigned_employee_manager_admin', validation: { required: true }, options: [opt('Torn'), opt('Wrong size'), opt('Normal wear'), opt('Lost'), opt('Other')] },
      ...lifecycleFields().filter((f) => f.field_key !== 'incident_type'),
    ],
  },
  tools_equipment: {
    key: 'tools_equipment', name: 'Tools / Equipment', type_code: 'TOOLS', code_prefix: 'TOOL',
    tracking_mode: 'serialized', return_policy: 'required', acknowledgement_policy: 'required',
    fields: [
      { field_key: 'tool_name', label: 'Tool / equipment name', scope: 'asset_details', field_type: 'short_text', validation: { required: true }, show_in_list: true, is_searchable: true },
      { field_key: 'manufacturer', label: 'Manufacturer', scope: 'asset_details', field_type: 'short_text' },
      { field_key: 'serial_number', label: 'Serial number', scope: 'asset_details', field_type: 'short_text', validation: { unique_scope: 'company', format: 'alphanumeric' } },
      { field_key: 'safety_check_due', label: 'Safety check due', scope: 'asset_details', field_type: 'date' },
      ...lifecycleFields(),
    ],
  },
});

function listStarterTemplates() {
  return Object.values(STARTER_TEMPLATES).map((template) => ({
    key: template.key,
    name: template.name,
    tracking_mode: template.tracking_mode,
    return_policy: template.return_policy,
    field_count: template.fields.length,
  }));
}

function cloneTemplate(templateKey) {
  const template = STARTER_TEMPLATES[templateKey];
  if (!template) fail(400, 'unknown_starter_template', { template: templateKey });
  return JSON.parse(JSON.stringify(template));
}

function normalizeFieldInput(raw, index) {
  const parsed = fieldInputSchema.safeParse(raw);
  if (!parsed.success) {
    fail(400, 'invalid_schema', {
      field_index: index,
      validation: parsed.error.flatten(),
    });
  }
  const field = parsed.data;
  field.stable_field_id = field.stable_field_id || crypto.randomUUID();
  field.field_key = field.field_key || slugify(field.label);
  field.validation = field.validation || {};
  field.visibility = field.visibility || 'manager_admin';
  field.conditional_rule = field.conditional_rule || null;
  field.employee_input = field.employee_input || false;
  field.is_active = field.is_active !== false;
  field.sort_order = field.sort_order ?? index;
  field.show_in_list = field.show_in_list || false;
  field.is_filterable = field.is_filterable || false;
  field.is_searchable = field.is_searchable || false;
  field.is_exportable = field.is_exportable !== false;
  field.options = (field.options || []).map((rawOption, optionIndex) => ({
    ...rawOption,
    stable_option_id: rawOption.stable_option_id || crypto.randomUUID(),
    option_key: rawOption.option_key || slugify(rawOption.label).replace(/_/g, '-'),
    sort_order: rawOption.sort_order ?? optionIndex,
    is_active: rawOption.is_active !== false,
  }));
  return field;
}

function issue(issues, field, code, message, path) {
  issues.push({
    field_id: field?.stable_field_id || null,
    field_key: field?.field_key || null,
    code,
    message,
    ...(path ? { path } : {}),
  });
}

function validateFieldConfiguration(field, issues) {
  const v = field.validation;
  if (field.employee_input && field.scope === 'asset_details') {
    issue(issues, field, 'employee_input_not_allowed',
      'Asset Details values are admin-write only.', 'employee_input');
  }
  if (field.employee_input && field.visibility !== 'assigned_employee_manager_admin') {
    issue(issues, field, 'employee_input_hidden',
      'Employee-input fields must be visible to the assigned employee.', 'visibility');
  }
  if (SELECT_FIELD_TYPES.has(field.field_type)) {
    if (field.options.length === 0) {
      issue(issues, field, 'options_required', 'Select fields require at least one option.', 'options');
    }
  } else if (field.options.length > 0) {
    issue(issues, field, 'options_not_allowed', 'Only select fields may define options.', 'options');
  }
  const optionIds = new Set();
  const optionKeys = new Set();
  for (const option of field.options) {
    if (optionIds.has(option.stable_option_id)) {
      issue(issues, field, 'duplicate_option_id', 'Option IDs must be unique.', 'options');
    }
    if (optionKeys.has(option.option_key)) {
      issue(issues, field, 'duplicate_option_key', 'Option keys must be unique.', 'options');
    }
    optionIds.add(option.stable_option_id);
    optionKeys.add(option.option_key);
  }
  if (v.unique_scope && !UNIQUE_FIELD_TYPES.has(field.field_type)) {
    issue(issues, field, 'unique_not_supported',
      'Uniqueness is not supported for this field type.', 'validation.unique_scope');
  }
  if ((v.min_length !== undefined || v.max_length !== undefined || v.format)
      && !TEXT_FIELD_TYPES.has(field.field_type)) {
    issue(issues, field, 'text_validation_not_supported',
      'Text length and format rules apply only to text fields.', 'validation');
  }
  if (v.min_length !== undefined && v.max_length !== undefined && v.min_length > v.max_length) {
    issue(issues, field, 'invalid_length_range',
      'Minimum length cannot exceed maximum length.', 'validation');
  }
  if ((v.min_value !== undefined || v.max_value !== undefined)
      && !COMPARABLE_FIELD_TYPES.has(field.field_type)) {
    issue(issues, field, 'range_not_supported',
      'Minimum/maximum values require a number or date field.', 'validation');
  }
  if (v.min_value !== undefined && v.max_value !== undefined
      && Number(v.min_value) > Number(v.max_value)) {
    issue(issues, field, 'invalid_value_range',
      'Minimum value cannot exceed maximum value.', 'validation');
  }
  if (v.decimal_precision !== undefined && !['decimal', 'currency_inr'].includes(field.field_type)) {
    issue(issues, field, 'precision_not_supported',
      'Decimal precision applies only to decimal and INR amount fields.', 'validation.decimal_precision');
  }
  if (field.field_type === 'currency_inr' && (v.decimal_precision ?? 2) > 2) {
    issue(issues, field, 'currency_precision_exceeded',
      'INR amounts support at most two decimal places.', 'validation.decimal_precision');
  }
  if ((v.min_choices !== undefined || v.max_choices !== undefined)
      && field.field_type !== 'multi_select') {
    issue(issues, field, 'choice_count_not_supported',
      'Choice-count rules apply only to multi-select fields.', 'validation');
  }
  if (v.min_choices !== undefined && v.max_choices !== undefined
      && v.min_choices > v.max_choices) {
    issue(issues, field, 'invalid_choice_range',
      'Minimum choices cannot exceed maximum choices.', 'validation');
  }
  const hasFileValidation = v.file_types || v.max_file_size_mb || v.max_files;
  if (hasFileValidation && !FILE_FIELD_TYPES.has(field.field_type)) {
    issue(issues, field, 'file_validation_not_supported',
      'File rules apply only to image and private-document fields.', 'validation');
  }
  if (v.default_value !== undefined) {
    const checked = normalizeValue(field, v.default_value, { mode: 'admin' });
    if (!checked.ok) {
      issue(issues, field, 'invalid_default_value', checked.message, 'validation.default_value');
    }
  }
}

function allowedOperator(fieldType, operator) {
  if (['equals', 'not_equals', 'is_set'].includes(operator)) return true;
  if (operator === 'contains') {
    return TEXT_FIELD_TYPES.has(fieldType) || SELECT_FIELD_TYPES.has(fieldType);
  }
  return COMPARABLE_FIELD_TYPES.has(fieldType);
}

function validateDependencies(fields, issues) {
  const byId = new Map(fields.map((field) => [field.stable_field_id, field]));
  for (const field of fields) {
    const rule = field.conditional_rule;
    if (!rule) continue;
    for (const [ruleName, group] of Object.entries(rule)) {
      if (!group) continue;
      for (const condition of group.conditions) {
        const dependency = byId.get(condition.field_id);
        if (!dependency) {
          issue(issues, field, 'unknown_dependency',
            'Conditional rule references an unknown field.', `conditional_rule.${ruleName}`);
          continue;
        }
        if (dependency.stable_field_id === field.stable_field_id) {
          issue(issues, field, 'self_dependency',
            'A field cannot depend on itself.', `conditional_rule.${ruleName}`);
        }
        if (dependency.scope !== field.scope) {
          issue(issues, field, 'cross_scope_dependency',
            'Conditional rules may reference only the same lifecycle scope.',
            `conditional_rule.${ruleName}`);
        }
        if (!dependency.is_active) {
          issue(issues, field, 'retired_dependency',
            'Conditional rules cannot reference a retired field.',
            `conditional_rule.${ruleName}`);
        }
        if (dependency.sort_order >= field.sort_order) {
          issue(issues, field, 'later_field_dependency',
            'Conditional rules may reference only earlier fields.',
            `conditional_rule.${ruleName}`);
        }
        if (VISIBILITY_RANK[dependency.visibility] > VISIBILITY_RANK[field.visibility]) {
          issue(issues, field, 'hidden_field_dependency',
            'A condition cannot depend on a field hidden from this field audience.',
            `conditional_rule.${ruleName}`);
        }
        if (!allowedOperator(dependency.field_type, condition.operator)) {
          issue(issues, field, 'operator_not_supported',
            `${condition.operator} is not supported for ${dependency.field_type}.`,
            `conditional_rule.${ruleName}`);
        }
        if (condition.operator !== 'is_set') {
          const checked = normalizeValue(dependency, condition.value, { mode: 'admin', condition: true });
          if (!checked.ok) {
            issue(issues, field, 'invalid_condition_value', checked.message,
              `conditional_rule.${ruleName}`);
          }
        }
      }
    }
  }
}

function validatePublishedCompatibility(fields, publishedFields, issues) {
  if (!publishedFields || publishedFields.length === 0) return;
  const nextById = new Map(fields.map((field) => [field.stable_field_id, field]));
  for (const oldField of publishedFields) {
    const next = nextById.get(oldField.stable_field_id);
    if (!next) {
      issue(issues, oldField, 'published_field_must_be_retired',
        'Published fields must be retained and retired, never erased.');
      continue;
    }
    if (next.field_key !== oldField.field_key) {
      issue(issues, next, 'published_field_key_immutable',
        'A published field key cannot change.', 'field_key');
    }
    if (next.field_type !== oldField.field_type) {
      issue(issues, next, 'published_field_type_immutable',
        'A published field type cannot change; create a new field and retire this one.', 'field_type');
    }
    if (next.scope !== oldField.scope) {
      issue(issues, next, 'published_field_scope_immutable',
        'A published field lifecycle scope cannot change.', 'scope');
    }
    const nextOptions = new Map(next.options.map((option) => [option.stable_option_id, option]));
    for (const oldOption of oldField.options || []) {
      const nextOption = nextOptions.get(oldOption.stable_option_id);
      if (!nextOption) {
        issue(issues, next, 'published_option_must_be_retired',
          `Published option "${oldOption.label}" must be retained and retired, never erased.`, 'options');
      } else if (nextOption.option_key !== oldOption.option_key) {
        issue(issues, next, 'published_option_key_immutable',
          `Published option key "${oldOption.option_key}" cannot change.`, 'options');
      }
    }
  }
}

function prepareDraftFields(rawFields, { publishedFields = [] } = {}) {
  if (!Array.isArray(rawFields)) fail(400, 'invalid_schema', { fields: 'array_required' });
  if (rawFields.length > 250) fail(400, 'invalid_schema', { fields: 'too_many_fields' });
  const fields = rawFields.map(normalizeFieldInput);
  const issues = [];
  const fieldIds = new Set();
  const fieldKeys = new Set();
  const scopeOrders = new Set();
  for (const field of fields) {
    if (fieldIds.has(field.stable_field_id)) {
      issue(issues, field, 'duplicate_field_id', 'Stable field IDs must be unique.');
    }
    if (fieldKeys.has(field.field_key)) {
      issue(issues, field, 'duplicate_field_key', 'Field keys must be unique.');
    }
    const orderKey = `${field.scope}:${field.sort_order}`;
    if (scopeOrders.has(orderKey)) {
      issue(issues, field, 'duplicate_sort_order',
        'Field order must be unique within each lifecycle scope.', 'sort_order');
    }
    fieldIds.add(field.stable_field_id);
    fieldKeys.add(field.field_key);
    scopeOrders.add(orderKey);
    validateFieldConfiguration(field, issues);
  }
  validateDependencies(fields, issues);
  validatePublishedCompatibility(fields, publishedFields, issues);
  if (issues.length) fail(422, 'schema_validation_failed', { fields: issues });
  return fields.sort((a, b) => {
    const scopeDelta = FIELD_SCOPES.indexOf(a.scope) - FIELD_SCOPES.indexOf(b.scope);
    return scopeDelta || a.sort_order - b.sort_order || a.field_key.localeCompare(b.field_key);
  });
}

function isMissing(value) {
  return value === undefined || value === null
    || (typeof value === 'string' && value.trim() === '')
    || (Array.isArray(value) && value.length === 0);
}

function canonicalDecimal(input, precision, fixedPrecision = false) {
  const raw = typeof input === 'number' ? String(input) : String(input || '').trim();
  const match = /^(-?)(\d+)(?:\.(\d+))?$/.exec(raw);
  if (!match) return null;
  const sign = match[1];
  let integer = match[2].replace(/^0+(?=\d)/, '');
  let fraction = match[3] || '';
  if (fraction.length > precision) return null;
  if (fixedPrecision) fraction = fraction.padEnd(precision, '0');
  else fraction = fraction.replace(/0+$/, '');
  if (integer === '0' && !/[1-9]/.test(fraction)) return fixedPrecision && precision
    ? `0.${'0'.repeat(precision)}` : '0';
  return `${sign}${integer}${fraction ? `.${fraction}` : ''}`;
}

function validDate(value) {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(value)) return false;
  const date = new Date(`${value}T00:00:00.000Z`);
  return !Number.isNaN(date.getTime()) && date.toISOString().slice(0, 10) === value;
}

function checkRange(field, value, comparable) {
  const { min_value: min, max_value: max } = field.validation || {};
  if (min !== undefined && comparable < (COMPARABLE_FIELD_TYPES.has(field.field_type)
    && NUMERIC_FIELD_TYPES.has(field.field_type) ? Number(min) : String(min))) {
    return { ok: false, code: 'below_minimum', message: `Value must be at least ${min}.` };
  }
  if (max !== undefined && comparable > (COMPARABLE_FIELD_TYPES.has(field.field_type)
    && NUMERIC_FIELD_TYPES.has(field.field_type) ? Number(max) : String(max))) {
    return { ok: false, code: 'above_maximum', message: `Value must be at most ${max}.` };
  }
  return { ok: true, value };
}

function checkTextFormat(format, value) {
  switch (format) {
    case 'letters': return /^[\p{L}\s]+$/u.test(value);
    case 'alphanumeric': return /^[\p{L}\p{N}\s._/-]+$/u.test(value);
    case 'email': return /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(value);
    case 'phone': return /^\+?[0-9][0-9\s()-]{6,19}$/.test(value);
    case 'url': {
      try {
        const url = new URL(value);
        return url.protocol === 'https:' || url.protocol === 'http:';
      } catch (_) {
        return false;
      }
    }
    default: return true;
  }
}

function normalizeValue(field, rawValue, { mode = 'admin', condition = false } = {}) {
  const v = field.validation || {};
  switch (field.field_type) {
    case 'short_text':
    case 'long_text': {
      if (typeof rawValue !== 'string') {
        return { ok: false, code: 'invalid_text', message: 'Enter a text value.' };
      }
      const value = rawValue.trim();
      if (v.min_length !== undefined && value.length < v.min_length) {
        return { ok: false, code: 'text_too_short', message: `Enter at least ${v.min_length} characters.` };
      }
      if (v.max_length !== undefined && value.length > v.max_length) {
        return { ok: false, code: 'text_too_long', message: `Enter no more than ${v.max_length} characters.` };
      }
      if (v.format && !checkTextFormat(v.format, value)) {
        return { ok: false, code: `invalid_${v.format}`, message: `Value does not match ${v.format} format.` };
      }
      return { ok: true, value, slot: 'textValue' };
    }
    case 'integer': {
      const raw = mode === 'import' && typeof rawValue === 'string' ? rawValue.trim() : rawValue;
      if (!(typeof raw === 'number' && Number.isSafeInteger(raw))
          && !(typeof raw === 'string' && /^-?\d+$/.test(raw))) {
        return { ok: false, code: 'invalid_integer', message: 'Enter a whole number.' };
      }
      let value = String(raw).replace(/^(-?)0+(?=\d)/, '$1');
      if (Number(value) === 0) value = '0';
      const ranged = checkRange(field, value, Number(value));
      return ranged.ok ? { ok: true, value, slot: 'numericValue' } : ranged;
    }
    case 'decimal':
    case 'currency_inr': {
      const precision = field.field_type === 'currency_inr'
        ? Math.min(v.decimal_precision ?? 2, 2)
        : (v.decimal_precision ?? 10);
      const value = canonicalDecimal(rawValue, precision, field.field_type === 'currency_inr');
      if (value === null) {
        return { ok: false, code: 'invalid_decimal', message: `Enter a number with at most ${precision} decimal places.` };
      }
      const ranged = checkRange(field, value, Number(value));
      return ranged.ok ? { ok: true, value, slot: 'numericValue' } : ranged;
    }
    case 'boolean': {
      let value = rawValue;
      if (mode === 'import' && typeof value === 'string') {
        const lowered = value.trim().toLowerCase();
        if (['true', 'yes', 'y', '1'].includes(lowered)) value = true;
        if (['false', 'no', 'n', '0'].includes(lowered)) value = false;
      }
      if (typeof value !== 'boolean') {
        return { ok: false, code: 'invalid_boolean', message: 'Choose Yes or No.' };
      }
      return { ok: true, value, slot: 'booleanValue' };
    }
    case 'date': {
      const value = String(rawValue || '').trim();
      if (!validDate(value)) {
        return { ok: false, code: 'invalid_date', message: 'Enter a valid date in YYYY-MM-DD format.' };
      }
      const ranged = checkRange(field, value, value);
      return ranged.ok ? { ok: true, value, slot: 'dateValue' } : ranged;
    }
    case 'datetime': {
      const parsed = new Date(rawValue);
      if (Number.isNaN(parsed.getTime())) {
        return { ok: false, code: 'invalid_datetime', message: 'Enter a valid date and time.' };
      }
      const value = parsed.toISOString();
      const ranged = checkRange(field, value, value);
      return ranged.ok ? { ok: true, value, slot: 'timestampValue' } : ranged;
    }
    case 'single_select': {
      const value = String(rawValue || '').trim();
      const option = (field.options || []).find((candidate) => candidate.stable_option_id === value);
      if (!option || !option.is_active) {
        return { ok: false, code: 'invalid_option', message: 'Choose an active option.' };
      }
      return { ok: true, value: [value], slot: 'optionValueIds' };
    }
    case 'multi_select': {
      const value = Array.isArray(rawValue)
        ? [...new Set(rawValue.map((item) => String(item).trim()).filter(Boolean))] : null;
      if (!value) {
        return { ok: false, code: 'invalid_options', message: 'Choose one or more options.' };
      }
      const active = new Set((field.options || [])
        .filter((option) => option.is_active).map((option) => option.stable_option_id));
      if (value.some((id) => !active.has(id))) {
        return { ok: false, code: 'invalid_option', message: 'One or more choices are retired or unknown.' };
      }
      if (v.min_choices !== undefined && value.length < v.min_choices) {
        return { ok: false, code: 'too_few_choices', message: `Choose at least ${v.min_choices} options.` };
      }
      if (v.max_choices !== undefined && value.length > v.max_choices) {
        return { ok: false, code: 'too_many_choices', message: `Choose no more than ${v.max_choices} options.` };
      }
      return { ok: true, value, slot: 'optionValueIds' };
    }
    case 'image':
    case 'private_document': {
      let value = Array.isArray(rawValue) ? rawValue : [rawValue];
      value = [...new Set(value.map(String))];
      if (value.some((id) => !UUID_RE.test(id))) {
        return { ok: false, code: 'invalid_attachment', message: 'Attachment IDs must be valid UUIDs.' };
      }
      if ((v.max_files ?? 1) < value.length) {
        return { ok: false, code: 'too_many_files', message: `Upload no more than ${v.max_files ?? 1} files.` };
      }
      return { ok: true, value, slot: 'jsonValue' };
    }
    default:
      return { ok: false, code: 'unsupported_field_type', message: 'Unsupported field type.' };
  }
}

function comparable(value) {
  if (Array.isArray(value)) return value;
  if (typeof value === 'number' || typeof value === 'boolean') return value;
  const numeric = Number(value);
  return value !== '' && Number.isFinite(numeric) ? numeric : value;
}

function conditionMatches(condition, values) {
  const actual = values.get(condition.field_id);
  const equalityActual = Array.isArray(actual) && actual.length === 1
    && !Array.isArray(condition.value) ? actual[0] : actual;
  if (condition.operator === 'is_set') return !isMissing(actual);
  const expected = condition.value;
  switch (condition.operator) {
    case 'equals': return JSON.stringify(equalityActual) === JSON.stringify(expected);
    case 'not_equals': return JSON.stringify(equalityActual) !== JSON.stringify(expected);
    case 'contains': return Array.isArray(actual)
      ? actual.includes(expected) : String(actual || '').includes(String(expected || ''));
    case 'greater_than': return comparable(actual) > comparable(expected);
    case 'greater_than_or_equal': return comparable(actual) >= comparable(expected);
    case 'less_than': return comparable(actual) < comparable(expected);
    case 'less_than_or_equal': return comparable(actual) <= comparable(expected);
    default: return false;
  }
}

function groupMatches(group, values) {
  if (!group) return false;
  const matches = group.conditions.map((condition) => conditionMatches(condition, values));
  return group.combinator === 'any' ? matches.some(Boolean) : matches.every(Boolean);
}

function roleCanSee(role, visibility) {
  if (role === 'super_admin' || role === 'admin') return true;
  if (role === 'manager') return visibility !== 'admin_only';
  return visibility === 'assigned_employee_manager_admin';
}

function schemaForRole(schema, role) {
  if (!schema) return null;
  return {
    ...schema,
    fields: (schema.fields || []).filter((field) => roleCanSee(role, field.visibility)),
  };
}

function addFieldError(fieldErrors, id, code, message) {
  if (!fieldErrors[id]) fieldErrors[id] = [];
  fieldErrors[id].push({ code, message });
}

function valueEntries(values) {
  if (Array.isArray(values)) {
    return values.map((entry) => [entry.field_id || entry.stable_field_id, entry.value]);
  }
  if (values && typeof values === 'object') return Object.entries(values);
  return [];
}

/**
 * Pure runtime validator shared by API mutations and CSV preview.
 * It never drops unknown/retired/hidden fields. Errors are keyed by stable field ID.
 */
function validateFieldValues({
  fields,
  values,
  scope,
  mode = 'admin',
  actorRole = mode === 'employee' ? 'user' : 'admin',
  employeeInput = mode === 'employee',
}) {
  const canonical = canonicalScope(scope);
  const fieldErrors = {};
  const rawValues = new Map();
  for (const [id, value] of valueEntries(values)) {
    if (!id || rawValues.has(id)) {
      addFieldError(fieldErrors, id || '_schema', 'duplicate_field', 'Each field may be submitted once.');
    } else {
      rawValues.set(id, value);
    }
  }
  const allById = new Map(fields.map((field) => [field.stable_field_id, field]));
  for (const id of rawValues.keys()) {
    const field = allById.get(id);
    if (!field) {
      addFieldError(fieldErrors, id, 'unknown_field', 'Field is unknown for this schema version.');
    } else if (!field.is_active) {
      addFieldError(fieldErrors, id, 'retired_field', 'Field has been retired.');
    } else if (field.scope !== canonical) {
      addFieldError(fieldErrors, id, 'wrong_scope', 'Field does not belong to this lifecycle step.');
    }
  }

  const normalized = [];
  const clearFieldIds = [];
  const scoped = fields
    .filter((field) => field.scope === canonical && field.is_active)
    .sort((a, b) => a.sort_order - b.sort_order);
  for (const field of scoped) {
    const id = field.stable_field_id;
    const visible = roleCanSee(actorRole, field.visibility)
      && (!employeeInput || field.employee_input);
    const shown = !field.conditional_rule?.show_when
      || groupMatches(field.conditional_rule.show_when, rawValues);
    const submitted = rawValues.has(id);
    if ((!visible || !shown) && submitted) {
      addFieldError(fieldErrors, id, visible ? 'hidden_by_condition' : 'field_not_visible',
        visible ? 'Field is not applicable for the supplied answers.' : 'Field is not visible to this actor.');
      continue;
    }
    if (!visible || !shown) continue;

    let raw = rawValues.get(id);
    if (!submitted && isMissing(raw) && field.validation?.default_value !== undefined) {
      raw = field.validation.default_value;
      rawValues.set(id, raw);
    }
    const required = field.validation?.required === true
      || groupMatches(field.conditional_rule?.require_when, rawValues);
    if (isMissing(raw)) {
      if (required) addFieldError(fieldErrors, id, 'required', 'This field is required.');
      else if (submitted) clearFieldIds.push(id);
      continue;
    }
    const checked = normalizeValue(field, raw, { mode });
    if (!checked.ok) {
      addFieldError(fieldErrors, id, checked.code, checked.message);
      continue;
    }
    rawValues.set(id, checked.value);
    normalized.push({
      fieldId: id,
      stableFieldId: id,
      fieldDefinitionId: field.id || field.field_definition_id || null,
      schemaVersionId: field.schema_version_id || null,
      fieldType: field.field_type,
      value: checked.value,
      slot: checked.slot,
      validation: field.validation || {},
      field,
    });
  }
  return {
    ok: Object.keys(fieldErrors).length === 0,
    fieldErrors,
    normalized,
    clearFieldIds,
  };
}

function uniquenessHash(fieldType, value) {
  let canonical = value;
  if (typeof value === 'string') canonical = value.trim().toLocaleLowerCase('en-IN');
  if (Array.isArray(value)) canonical = [...value].sort();
  return crypto.createHash('sha256')
    .update(`${fieldType}:${JSON.stringify(canonical)}`)
    .digest('hex');
}

const TYPE_COLUMNS = `t.id, t.tenant_id, t.name, t.type_code, t.tracking_mode,
  t.return_policy, t.code_prefix, t.acknowledgement_policy, t.is_active,
  t.current_published_version_id, t.revision, t.created_by, t.updated_by,
  t.created_at, t.updated_at`;

function parseTypeBasics(input) {
  const parsed = typeBasicsSchema.safeParse(input);
  if (!parsed.success) fail(400, 'invalid_body', parsed.error.flatten());
  return {
    ...parsed.data,
    acknowledgement_policy: parsed.data.acknowledgement_policy || 'required',
  };
}

function typeConfigFromBasics(basics) {
  return {
    name: basics.name,
    tracking_mode: basics.tracking_mode,
    return_policy: basics.return_policy,
    code_prefix: basics.code_prefix,
    acknowledgement_policy: basics.acknowledgement_policy || 'required',
  };
}

function typeConfigFromType(type) {
  return typeConfigFromBasics(type);
}

function typeViewForSchema(type, schema, mode) {
  if (mode !== 'draft' || !schema?.type_config) return type;
  return {
    ...type,
    ...schema.type_config,
    // The immutable logical code is tenant/type identity, not draft config.
    type_code: type.type_code,
  };
}

async function fetchAssetType(db, tenantId, id, { lock = false } = {}) {
  const { rows } = await db.query(
    `SELECT ${TYPE_COLUMNS}, v.version_number AS current_published_version
       FROM anvatrix.asset_types t
       LEFT JOIN anvatrix.asset_schema_versions v
         ON v.id = t.current_published_version_id AND v.tenant_id = t.tenant_id
      WHERE t.tenant_id = $1 AND t.id = $2
      ${lock ? 'FOR UPDATE OF t' : ''}`,
    [tenantId, id],
  );
  return rows[0] || null;
}

async function listAssetTypes(db, tenantId, {
  page = 1,
  limit = 50,
  search = '',
  active,
  trackingMode,
  returnPolicy,
} = {}) {
  const where = ['t.tenant_id = $1'];
  const params = [tenantId];
  if (search) {
    params.push(`%${search}%`);
    where.push(`(t.name ILIKE $${params.length} OR t.type_code ILIKE $${params.length})`);
  }
  if (active !== undefined && active !== null) {
    params.push(Boolean(active));
    where.push(`t.is_active = $${params.length}`);
  }
  if (trackingMode) {
    params.push(trackingMode);
    where.push(`t.tracking_mode = $${params.length}`);
  }
  if (returnPolicy) {
    params.push(returnPolicy);
    where.push(`t.return_policy = $${params.length}`);
  }
  const countParams = [...params];
  params.push(limit, (page - 1) * limit);
  const [count, result] = await Promise.all([
    db.query(
      `SELECT count(*)::int AS total FROM anvatrix.asset_types t WHERE ${where.join(' AND ')}`,
      countParams,
    ),
    db.query(
      `SELECT ${TYPE_COLUMNS}, v.version_number AS current_published_version,
              (SELECT count(*)::int FROM anvatrix.asset_records r
                WHERE r.tenant_id = t.tenant_id AND r.asset_type_id = t.id) AS asset_count
         FROM anvatrix.asset_types t
         LEFT JOIN anvatrix.asset_schema_versions v
           ON v.id = t.current_published_version_id AND v.tenant_id = t.tenant_id
        WHERE ${where.join(' AND ')}
        ORDER BY t.is_active DESC, t.name ASC, t.id ASC
        LIMIT $${params.length - 1} OFFSET $${params.length}`,
      params,
    ),
  ]);
  return {
    data: result.rows,
    page,
    limit,
    total: Number(count.rows[0]?.total || 0),
  };
}

async function loadSchemaByVersion(db, tenantId, versionId) {
  const { rows: versions } = await db.query(
    `SELECT v.id, v.tenant_id, v.asset_type_id, v.status, v.version_number,
            v.revision, v.type_config, v.change_note, v.published_checksum, v.created_by,
            v.published_by, v.created_at, v.updated_at, v.published_at
       FROM anvatrix.asset_schema_versions v
      WHERE v.tenant_id = $1 AND v.id = $2`,
    [tenantId, versionId],
  );
  if (!versions.length) return null;
  const { rows: fieldRows } = await db.query(
    `SELECT id, tenant_id, schema_version_id, stable_field_id, field_key, scope,
            field_type, label, help_text, placeholder, validation, visibility,
            conditional_rule, employee_input, is_active, sort_order, show_in_list,
            is_filterable, is_searchable, is_exportable, created_at, updated_at
       FROM anvatrix.asset_field_definitions
      WHERE tenant_id = $1 AND schema_version_id = $2
      ORDER BY scope, sort_order, field_key, id`,
    [tenantId, versionId],
  );
  const { rows: optionRows } = await db.query(
    `SELECT id, field_definition_id, stable_option_id, option_key, label,
            sort_order, is_active, retired_at, created_at, updated_at
       FROM anvatrix.asset_field_options
      WHERE tenant_id = $1 AND schema_version_id = $2
      ORDER BY field_definition_id, sort_order, option_key, id`,
    [tenantId, versionId],
  );
  const optionsByField = new Map();
  for (const option of optionRows) {
    if (!optionsByField.has(option.field_definition_id)) optionsByField.set(option.field_definition_id, []);
    optionsByField.get(option.field_definition_id).push(option);
  }
  return {
    ...versions[0],
    fields: fieldRows.map((field) => ({
      ...field,
      validation: field.validation || {},
      conditional_rule: field.conditional_rule || null,
      options: optionsByField.get(field.id) || [],
    })),
  };
}

/**
 * Loads the immutable schema captured by a lifecycle owner. Runtime detail
 * surfaces must use this helper instead of the type's current schema so old
 * assignments/requests remain readable without widening field visibility.
 */
async function getSchemaByVersion(db, tenantId, versionId, role, {
  scope,
  inputOnly = false,
} = {}) {
  const schema = await loadSchemaByVersion(db, tenantId, versionId);
  if (!schema || schema.status !== 'published') return null;
  const canonical = scope ? canonicalScope(scope) : null;
  const visible = schemaForRole(schema, role);
  return {
    ...visible,
    fields: visible.fields.filter((field) => (!canonical || field.scope === canonical)
      && (!inputOnly || field.employee_input === true)),
  };
}

async function getSchema(db, tenantId, assetTypeId, mode = 'published') {
  const type = await fetchAssetType(db, tenantId, assetTypeId);
  if (!type) return null;
  let versionId = type.current_published_version_id;
  if (mode === 'draft') {
    const { rows } = await db.query(
      `SELECT id FROM anvatrix.asset_schema_versions
        WHERE tenant_id = $1 AND asset_type_id = $2 AND status = 'draft'`,
      [tenantId, assetTypeId],
    );
    versionId = rows[0]?.id || null;
  }
  const schema = versionId ? await loadSchemaByVersion(db, tenantId, versionId) : null;
  return {
    type: typeViewForSchema(type, schema, mode),
    live_type: mode === 'draft' && schema ? type : undefined,
    schema,
  };
}

async function insertDefinitionRows(db, tenantId, versionId, fields) {
  for (const field of fields) {
    // Sequential writes preserve deterministic error attribution and remain inside
    // tenantContext's single transaction (max 250 fields, admin-only operation).
    // eslint-disable-next-line no-await-in-loop
    const { rows } = await db.query(
      `INSERT INTO anvatrix.asset_field_definitions
         (tenant_id, schema_version_id, stable_field_id, field_key, scope, field_type,
          label, help_text, placeholder, validation, visibility, conditional_rule,
          employee_input, is_active, sort_order, show_in_list, is_filterable,
          is_searchable, is_exportable)
       VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10::jsonb,$11,$12::jsonb,$13,$14,$15,$16,$17,$18,$19)
       RETURNING id`,
      [
        tenantId, versionId, field.stable_field_id, field.field_key, field.scope,
        field.field_type, field.label, field.help_text || null, field.placeholder || null,
        JSON.stringify(field.validation || {}), field.visibility,
        field.conditional_rule ? JSON.stringify(field.conditional_rule) : null,
        field.employee_input, field.is_active, field.sort_order, field.show_in_list,
        field.is_filterable, field.is_searchable, field.is_exportable,
      ],
    );
    const definitionId = rows[0].id;
    for (const option of field.options || []) {
      // eslint-disable-next-line no-await-in-loop
      await db.query(
        `INSERT INTO anvatrix.asset_field_options
           (tenant_id, schema_version_id, field_definition_id, stable_option_id,
            option_key, label, sort_order, is_active, retired_at)
         VALUES ($1,$2,$3,$4,$5,$6,$7,$8,CASE WHEN $8 THEN NULL ELSE now() END)`,
        [tenantId, versionId, definitionId, option.stable_option_id,
          option.option_key, option.label, option.sort_order, option.is_active],
      );
    }
  }
}

function createPayload(input) {
  const template = input.starter_template ? cloneTemplate(input.starter_template) : null;
  if (template && input.fields !== undefined) {
    fail(400, 'template_fields_conflict', {
      message: 'Create from a template first, then edit its generated draft.',
    });
  }
  const basicInput = template ? {
    name: input.name || template.name,
    type_code: input.type_code || template.type_code,
    tracking_mode: input.tracking_mode || template.tracking_mode,
    return_policy: input.return_policy || template.return_policy,
    code_prefix: input.code_prefix || template.code_prefix,
    acknowledgement_policy: input.acknowledgement_policy || template.acknowledgement_policy,
  } : {
    name: input.name,
    type_code: input.type_code,
    tracking_mode: input.tracking_mode,
    return_policy: input.return_policy,
    code_prefix: input.code_prefix,
    acknowledgement_policy: input.acknowledgement_policy,
  };
  return {
    basics: parseTypeBasics(basicInput),
    fields: prepareDraftFields(template ? template.fields : (input.fields || [])),
  };
}

async function createAssetType(db, { tenantId, userId, input }) {
  const { basics, fields } = createPayload(input);
  const { rows: typeRows } = await db.query(
    `INSERT INTO anvatrix.asset_types
       (tenant_id, name, type_code, tracking_mode, return_policy, code_prefix,
        acknowledgement_policy, created_by, updated_by)
     VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$8)
     ON CONFLICT DO NOTHING
     RETURNING id`,
    [tenantId, basics.name, basics.type_code, basics.tracking_mode,
      basics.return_policy, basics.code_prefix, basics.acknowledgement_policy, userId],
  );
  if (!typeRows.length) fail(409, 'asset_type_exists');
  const typeId = typeRows[0].id;
  const { rows: versionRows } = await db.query(
    `INSERT INTO anvatrix.asset_schema_versions
       (tenant_id, asset_type_id, status, revision, type_config, created_by)
     VALUES ($1,$2,'draft',1,$3::jsonb,$4) RETURNING id`,
    [tenantId, typeId, JSON.stringify(typeConfigFromBasics(basics)), userId],
  );
  await insertDefinitionRows(db, tenantId, versionRows[0].id, fields);
  return getSchema(db, tenantId, typeId, 'draft');
}

async function saveDraft(db, { tenantId, userId, assetTypeId, expectedRevision, input }) {
  const type = await fetchAssetType(db, tenantId, assetTypeId, { lock: true });
  if (!type) fail(404, 'not_found');
  if (Number(type.revision) !== Number(expectedRevision)) {
    fail(409, 'schema_revision_conflict', {
      expected_revision: expectedRevision,
      current_revision: type.revision,
    });
  }
  const published = type.current_published_version_id
    ? await loadSchemaByVersion(db, tenantId, type.current_published_version_id) : null;
  const { rows: drafts } = await db.query(
    `SELECT id, type_config, change_note FROM anvatrix.asset_schema_versions
      WHERE tenant_id = $1 AND asset_type_id = $2 AND status = 'draft'
      FOR UPDATE`,
    [tenantId, assetTypeId],
  );
  const currentDraft = drafts[0] || null;
  const fields = prepareDraftFields(input.fields, { publishedFields: published?.fields || [] });
  const baseConfig = currentDraft?.type_config || typeConfigFromType(type);
  const basics = {
    name: input.name ?? baseConfig.name,
    type_code: type.type_code,
    tracking_mode: input.tracking_mode ?? baseConfig.tracking_mode,
    return_policy: input.return_policy ?? baseConfig.return_policy,
    code_prefix: input.code_prefix ?? baseConfig.code_prefix,
    acknowledgement_policy: input.acknowledgement_policy ?? baseConfig.acknowledgement_policy,
  };
  const parsedBasics = parseTypeBasics(basics);
  if (parsedBasics.tracking_mode !== type.tracking_mode) {
    const { rows } = await db.query(
      `SELECT 1 FROM anvatrix.asset_records
        WHERE tenant_id = $1 AND asset_type_id = $2 LIMIT 1`,
      [tenantId, assetTypeId],
    );
    if (rows.length) fail(409, 'tracking_mode_in_use');
  }
  const newRevision = Number(type.revision) + 1;
  const config = typeConfigFromBasics(parsedBasics);
  let draftId = currentDraft?.id;
  if (!draftId) {
    const inserted = await db.query(
      `INSERT INTO anvatrix.asset_schema_versions
         (tenant_id, asset_type_id, status, revision, type_config, change_note, created_by)
       VALUES ($1,$2,'draft',$3,$4::jsonb,$5,$6) RETURNING id`,
      [tenantId, assetTypeId, newRevision, JSON.stringify(config),
        input.change_note || null, userId],
    );
    draftId = inserted.rows[0].id;
  } else {
    await db.query(
      `DELETE FROM anvatrix.asset_field_definitions
        WHERE tenant_id = $1 AND schema_version_id = $2`,
      [tenantId, draftId],
    );
    await db.query(
      `UPDATE anvatrix.asset_schema_versions
          SET revision = $3, type_config = $4::jsonb, change_note = $5, updated_at = now()
        WHERE tenant_id = $1 AND id = $2`,
      [tenantId, draftId, newRevision, JSON.stringify(config),
        input.change_note === undefined ? currentDraft.change_note : input.change_note],
    );
  }
  await insertDefinitionRows(db, tenantId, draftId, fields);
  await db.query(
    `UPDATE anvatrix.asset_types
        SET revision = $3, updated_by = $4, updated_at = now()
      WHERE tenant_id = $1 AND id = $2`,
    [tenantId, assetTypeId, newRevision, userId],
  );
  return getSchema(db, tenantId, assetTypeId, 'draft');
}

function stableJson(value) {
  if (Array.isArray(value)) return `[${value.map(stableJson).join(',')}]`;
  if (value && typeof value === 'object') {
    return `{${Object.keys(value).sort().map((key) => `${JSON.stringify(key)}:${stableJson(value[key])}`).join(',')}}`;
  }
  return JSON.stringify(value);
}

function schemaChecksum(fields, typeConfig = {}) {
  const portableFields = fields.map((field) => ({
    stable_field_id: field.stable_field_id,
    field_key: field.field_key,
    scope: field.scope,
    field_type: field.field_type,
    label: field.label,
    help_text: field.help_text,
    placeholder: field.placeholder,
    validation: field.validation,
    visibility: field.visibility,
    conditional_rule: field.conditional_rule,
    employee_input: field.employee_input,
    is_active: field.is_active,
    sort_order: field.sort_order,
    show_in_list: field.show_in_list,
    is_filterable: field.is_filterable,
    is_searchable: field.is_searchable,
    is_exportable: field.is_exportable,
    options: (field.options || []).map((option) => ({
      stable_option_id: option.stable_option_id,
      option_key: option.option_key,
      label: option.label,
      sort_order: option.sort_order,
      is_active: option.is_active,
    })),
  }));
  return crypto.createHash('sha256').update(stableJson({
    type_config: typeConfig,
    fields: portableFields,
  })).digest('hex');
}

function draftInputFromField(field) {
  return {
    stable_field_id: field.stable_field_id,
    field_key: field.field_key,
    scope: field.scope,
    field_type: field.field_type,
    label: field.label,
    help_text: field.help_text ?? null,
    placeholder: field.placeholder ?? null,
    validation: field.validation || {},
    visibility: field.visibility,
    conditional_rule: field.conditional_rule || null,
    employee_input: field.employee_input,
    is_active: field.is_active,
    sort_order: field.sort_order,
    show_in_list: field.show_in_list,
    is_filterable: field.is_filterable,
    is_searchable: field.is_searchable,
    is_exportable: field.is_exportable,
    options: (field.options || []).map((option) => ({
      stable_option_id: option.stable_option_id,
      option_key: option.option_key,
      label: option.label,
      sort_order: option.sort_order,
      is_active: option.is_active,
    })),
  };
}

async function publishImpact(db, tenantId, assetTypeId, draft, published, liveType) {
  const requiredAssetFields = draft.fields.filter((field) => field.is_active
    && field.scope === 'asset_details' && field.validation?.required === true)
    .map((field) => field.stable_field_id);
  let recordsNeedingReview = 0;
  if (requiredAssetFields.length) {
    const { rows } = await db.query(
      `SELECT count(*)::int AS total
         FROM anvatrix.asset_records r
        WHERE r.tenant_id = $1 AND r.asset_type_id = $2
          AND EXISTS (
            SELECT 1 FROM unnest($3::uuid[]) required(stable_field_id)
             WHERE NOT EXISTS (
               SELECT 1 FROM anvatrix.asset_field_values fv
                WHERE fv.tenant_id = r.tenant_id
                  AND fv.asset_record_id = r.id
                  AND fv.stable_field_id = required.stable_field_id
             )
          )`,
      [tenantId, assetTypeId, requiredAssetFields],
    );
    recordsNeedingReview = Number(rows[0]?.total || 0);
  }
  const retiredOptions = [];
  const changedValidationFieldIds = [];
  const draftById = new Map(draft.fields.map((field) => [field.stable_field_id, field]));
  for (const oldField of published?.fields || []) {
    const next = draftById.get(oldField.stable_field_id);
    if (!next) continue;
    if (stableJson(oldField.validation || {}) !== stableJson(next.validation || {})) {
      changedValidationFieldIds.push(next.stable_field_id);
    }
    const nextOptions = new Map((next.options || []).map((option) => [option.stable_option_id, option]));
    for (const oldOption of oldField.options || []) {
      const option = nextOptions.get(oldOption.stable_option_id);
      if (oldOption.is_active && option && !option.is_active) {
        retiredOptions.push({
          field_id: next.stable_field_id,
          option_id: option.stable_option_id,
          label: oldOption.label,
          used_count: 0,
        });
      }
    }
  }
  for (const retired of retiredOptions) {
    // eslint-disable-next-line no-await-in-loop
    const { rows } = await db.query(
      `SELECT count(*)::int AS total FROM anvatrix.asset_field_values
        WHERE tenant_id = $1 AND stable_field_id = $2
          AND option_value_ids @> ARRAY[$3]::uuid[]`,
      [tenantId, retired.field_id, retired.option_id],
    );
    retired.used_count = Number(rows[0]?.total || 0);
  }
  let validationConflictCandidates = 0;
  if (changedValidationFieldIds.length) {
    const { rows } = await db.query(
      `SELECT count(*)::int AS total FROM anvatrix.asset_field_values
        WHERE tenant_id = $1 AND stable_field_id = ANY($2::uuid[])`,
      [tenantId, changedValidationFieldIds],
    );
    validationConflictCandidates = Number(rows[0]?.total || 0);
  }
  const draftConfig = draft.type_config || typeConfigFromType(liveType);
  const policyChanges = {};
  for (const key of [
    'name', 'tracking_mode', 'return_policy', 'code_prefix', 'acknowledgement_policy',
  ]) {
    if (draftConfig[key] !== liveType[key]) {
      policyChanges[key] = { from: liveType[key], to: draftConfig[key] };
    }
  }
  let openAssignmentsAffected = 0;
  if (policyChanges.return_policy || policyChanges.tracking_mode
      || policyChanges.acknowledgement_policy) {
    const { rows } = await db.query(
      `SELECT count(*)::int AS total
         FROM anvatrix.asset_assignments a
         JOIN anvatrix.asset_records r
           ON r.id = a.asset_record_id AND r.tenant_id = a.tenant_id
        WHERE a.tenant_id = $1 AND r.asset_type_id = $2 AND a.status <> 'closed'`,
      [tenantId, assetTypeId],
    );
    openAssignmentsAffected = Number(rows[0]?.total || 0);
  }
  return {
    records_needing_review: recordsNeedingReview,
    retired_options: retiredOptions,
    validation_conflict_candidates: validationConflictCandidates,
    type_config_changes: policyChanges,
    open_assignments_affected: openAssignmentsAffected,
  };
}

async function publishSchema(db, {
  tenantId,
  userId,
  assetTypeId,
  expectedRevision,
  previewOnly = false,
  changeNote,
}) {
  const type = await fetchAssetType(db, tenantId, assetTypeId, { lock: true });
  if (!type) fail(404, 'not_found');
  if (Number(type.revision) !== Number(expectedRevision)) {
    fail(409, 'schema_revision_conflict', {
      expected_revision: expectedRevision,
      current_revision: type.revision,
    });
  }
  const { rows } = await db.query(
    `SELECT id FROM anvatrix.asset_schema_versions
      WHERE tenant_id = $1 AND asset_type_id = $2 AND status = 'draft'
      FOR UPDATE`,
    [tenantId, assetTypeId],
  );
  if (!rows.length) fail(409, 'draft_not_found');
  const draft = await loadSchemaByVersion(db, tenantId, rows[0].id);
  const published = type.current_published_version_id
    ? await loadSchemaByVersion(db, tenantId, type.current_published_version_id) : null;
  const publishedConfig = parseTypeBasics({
    type_code: type.type_code,
    ...(draft.type_config || typeConfigFromType(type)),
  });
  prepareDraftFields(draft.fields.map(draftInputFromField), {
    publishedFields: published?.fields || [],
  });
  if (publishedConfig.tracking_mode !== type.tracking_mode) {
    const existing = await db.query(
      `SELECT 1 FROM anvatrix.asset_records
        WHERE tenant_id = $1 AND asset_type_id = $2 LIMIT 1`,
      [tenantId, assetTypeId],
    );
    if (existing.rows.length) fail(409, 'tracking_mode_in_use');
  }
  const impact = await publishImpact(db, tenantId, assetTypeId, draft, published, type);
  if (previewOnly) return {
    type: typeViewForSchema(type, draft, 'draft'),
    live_type: type,
    draft,
    impact,
    published: false,
  };
  const { rows: versionRows } = await db.query(
    `SELECT COALESCE(MAX(version_number), 0)::int + 1 AS next_version
       FROM anvatrix.asset_schema_versions
      WHERE tenant_id = $1 AND asset_type_id = $2 AND status = 'published'`,
    [tenantId, assetTypeId],
  );
  const versionNumber = Number(versionRows[0].next_version);
  const typeConfig = typeConfigFromBasics(publishedConfig);
  const checksum = schemaChecksum(draft.fields, typeConfig);
  await db.query(
    `UPDATE anvatrix.asset_schema_versions
        SET status = 'published', version_number = $3, change_note = $4,
            published_checksum = $5, published_by = $6,
            published_at = now(), updated_at = now()
      WHERE tenant_id = $1 AND id = $2 AND status = 'draft'`,
    [tenantId, draft.id, versionNumber, changeNote || draft.change_note || null, checksum, userId],
  );
  await db.query(
    `UPDATE anvatrix.asset_types
        SET name = $3, tracking_mode = $4, return_policy = $5, code_prefix = $6,
            acknowledgement_policy = $7, current_published_version_id = $8,
            updated_by = $9, updated_at = now()
      WHERE tenant_id = $1 AND id = $2`,
    [tenantId, assetTypeId, typeConfig.name, typeConfig.tracking_mode,
      typeConfig.return_policy, typeConfig.code_prefix,
      typeConfig.acknowledgement_policy, draft.id, userId],
  );
  return {
    type: await fetchAssetType(db, tenantId, assetTypeId),
    schema: await loadSchemaByVersion(db, tenantId, draft.id),
    impact,
    published: true,
  };
}

function freshCloneFields(fields) {
  const fieldIds = new Map(fields.map((field) => [field.stable_field_id, crypto.randomUUID()]));
  const optionIds = new Map();
  for (const field of fields) {
    for (const option of field.options || []) {
      optionIds.set(option.stable_option_id, crypto.randomUUID());
    }
  }
  return fields.map((field) => ({
    ...draftInputFromField(field),
    stable_field_id: fieldIds.get(field.stable_field_id),
    conditional_rule: field.conditional_rule ? JSON.parse(JSON.stringify(field.conditional_rule),
      (key, value) => {
        if (key === 'field_id' && fieldIds.has(value)) return fieldIds.get(value);
        if (key === 'value' && optionIds.has(value)) return optionIds.get(value);
        if (key === 'value' && Array.isArray(value)) {
          return value.map((item) => optionIds.get(item) || item);
        }
        return value;
      }) : null,
    options: (field.options || []).map((option) => ({
      option_key: option.option_key,
      label: option.label,
      sort_order: option.sort_order,
      is_active: option.is_active,
      stable_option_id: optionIds.get(option.stable_option_id),
    })),
  }));
}

async function duplicateAssetType(db, { tenantId, userId, assetTypeId, input }) {
  const source = await fetchAssetType(db, tenantId, assetTypeId);
  if (!source) fail(404, 'not_found');
  let schema = await getSchema(db, tenantId, assetTypeId, 'draft');
  if (!schema?.schema) schema = await getSchema(db, tenantId, assetTypeId, 'published');
  const sourceConfig = schema?.schema?.type_config || typeConfigFromType(source);
  return createAssetType(db, {
    tenantId,
    userId,
    input: {
      name: input.name,
      type_code: input.type_code,
      code_prefix: input.code_prefix,
      tracking_mode: input.tracking_mode || sourceConfig.tracking_mode,
      return_policy: input.return_policy || sourceConfig.return_policy,
      acknowledgement_policy: input.acknowledgement_policy
        || sourceConfig.acknowledgement_policy,
      fields: freshCloneFields(schema?.schema?.fields || []),
    },
  });
}

async function setAssetTypeStatus(db, {
  tenantId, userId, assetTypeId, isActive, expectedRevision,
}) {
  const { rows } = await db.query(
    `UPDATE anvatrix.asset_types
        SET is_active = $3, revision = revision + 1, updated_by = $4, updated_at = now()
      WHERE tenant_id = $1 AND id = $2 AND revision = $5
      RETURNING revision`,
    [tenantId, assetTypeId, isActive, userId, expectedRevision],
  );
  if (!rows.length) {
    const current = await fetchAssetType(db, tenantId, assetTypeId);
    if (!current) fail(404, 'not_found');
    fail(409, 'schema_revision_conflict', {
      expected_revision: expectedRevision,
      current_revision: current.revision,
    });
  }
  return fetchAssetType(db, tenantId, assetTypeId);
}

const OWNER_COLUMNS = Object.freeze({
  asset: 'asset_record_id',
  assignment: 'assignment_id',
  request: 'request_id',
  event: 'event_id',
});

function ownerColumn(ownerType) {
  const column = OWNER_COLUMNS[ownerType];
  if (!column) fail(400, 'invalid_owner_type');
  return column;
}

async function validateRuntimeAttachments(
  db, tenantId, normalized, fieldErrors, ownerType, ownerId, actorUserId,
) {
  const fileItems = normalized.filter((item) => FILE_FIELD_TYPES.has(item.fieldType));
  const attachmentIds = [...new Set(fileItems.flatMap((item) => item.value))];
  if (!attachmentIds.length) return;
  const { rows } = await db.query(
    `SELECT id, field_definition_id, content_type, byte_size, status, owner_type,
            owner_id, claimed_at, uploaded_by
       FROM anvatrix.asset_attachments
      WHERE tenant_id = $1 AND id = ANY($2::uuid[])
      FOR UPDATE`,
    [tenantId, attachmentIds],
  );
  const byId = new Map(rows.map((row) => [row.id, row]));
  for (const item of fileItems) {
    const rule = item.validation || {};
    for (const id of item.value) {
      const attachment = byId.get(id);
      if (!attachment) {
        addFieldError(fieldErrors, item.fieldId, 'attachment_not_found',
          'Attachment is unavailable or outside tenant scope.');
        continue;
      }
      const belongsToSameOwner = ownerType && ownerId
        && attachment.owner_type === ownerType && attachment.owner_id === ownerId;
      const mayClaim = !attachment.owner_id && !attachment.claimed_at
        && actorUserId && attachment.uploaded_by === actorUserId;
      if (attachment.status !== 'confirmed' || (!belongsToSameOwner && !mayClaim)) {
        addFieldError(fieldErrors, item.fieldId, 'attachment_unavailable',
          'Attachment is not confirmed or has already been claimed.');
      }
      if (attachment.field_definition_id
          && attachment.field_definition_id !== item.fieldDefinitionId) {
        addFieldError(fieldErrors, item.fieldId, 'attachment_field_mismatch',
          'Attachment was uploaded for a different field.');
      }
      if (item.fieldType === 'image' && !attachment.content_type.startsWith('image/')) {
        addFieldError(fieldErrors, item.fieldId, 'attachment_type_not_allowed',
          'This field accepts images only.');
      }
      if (rule.file_types?.length && !rule.file_types.includes(attachment.content_type)) {
        addFieldError(fieldErrors, item.fieldId, 'attachment_type_not_allowed',
          'Attachment type is not allowed for this field.');
      }
      if (rule.max_file_size_mb
          && Number(attachment.byte_size) > rule.max_file_size_mb * 1024 * 1024) {
        addFieldError(fieldErrors, item.fieldId, 'attachment_too_large',
          `Attachment exceeds ${rule.max_file_size_mb} MB.`);
      }
    }
  }
}

async function validateRuntimeValues(db, {
  tenantId,
  assetTypeId,
  schemaVersionId,
  scope,
  values,
  actorRole = 'admin',
  employeeInput = false,
  mode = employeeInput ? 'employee' : 'admin',
  ownerType,
  ownerId,
  actorUserId,
}) {
  const { rows } = await db.query(
    `SELECT v.id, v.status, v.asset_type_id, t.current_published_version_id
       FROM anvatrix.asset_schema_versions v
       JOIN anvatrix.asset_types t
         ON t.id = v.asset_type_id AND t.tenant_id = v.tenant_id
      WHERE v.tenant_id = $1 AND v.id = $2 AND v.asset_type_id = $3`,
    [tenantId, schemaVersionId, assetTypeId],
  );
  const version = rows[0];
  if (!version) fail(409, 'schema_version_conflict', { schema_version_id: schemaVersionId });
  if (version.status !== 'published') {
    fail(409, 'schema_version_conflict', { schema_version_id: schemaVersionId });
  }
  const canonical = canonicalScope(scope);
  if (['asset_details', 'issue_handover'].includes(canonical)
      && version.current_published_version_id !== schemaVersionId) {
    fail(409, 'schema_version_conflict', {
      schema_version_id: schemaVersionId,
      current_schema_version_id: version.current_published_version_id,
    });
  }
  const schema = await loadSchemaByVersion(db, tenantId, schemaVersionId);
  const result = validateFieldValues({
    fields: schema.fields,
    values,
    scope: canonical,
    mode,
    actorRole,
    employeeInput,
  });
  await validateRuntimeAttachments(
    db, tenantId, result.normalized, result.fieldErrors, ownerType, ownerId, actorUserId,
  );
  if (Object.keys(result.fieldErrors).length) {
    fail(422, 'validation_failed', { fields: result.fieldErrors });
  }
  const typed = result.normalized.map((item) => {
    const uniquenessScope = item.validation.unique_scope || null;
    return {
      ...item,
      tenantId,
      assetTypeId,
      schemaVersionId,
      textValue: item.slot === 'textValue' ? item.value : null,
      numericValue: item.slot === 'numericValue' ? item.value : null,
      booleanValue: item.slot === 'booleanValue' ? item.value : null,
      dateValue: item.slot === 'dateValue' ? item.value : null,
      timestampValue: item.slot === 'timestampValue' ? item.value : null,
      optionValueIds: item.slot === 'optionValueIds' ? item.value : null,
      jsonValue: item.slot === 'jsonValue' ? item.value : null,
      uniquenessScope,
      uniqueValueHash: uniquenessScope ? uniquenessHash(item.fieldType, item.value) : null,
    };
  });
  Object.defineProperty(typed, 'clearFieldIds', {
    value: Object.freeze([...result.clearFieldIds]),
    enumerable: false,
    configurable: false,
    writable: false,
  });
  const exclusionColumn = ownerType ? ownerColumn(ownerType) : null;
  for (const item of typed.filter((candidate) => candidate.uniquenessScope)) {
    const params = [tenantId, item.stableFieldId, item.uniqueValueHash];
    const where = [
      'tenant_id = $1',
      'stable_field_id = $2',
      'unique_value_hash = $3',
      `uniqueness_scope = '${item.uniquenessScope}'`,
    ];
    if (item.uniquenessScope === 'asset_type') {
      params.push(assetTypeId);
      where.push(`asset_type_id = $${params.length}`);
    }
    if (exclusionColumn && ownerId) {
      params.push(ownerId);
      where.push(`(${exclusionColumn} IS NULL OR ${exclusionColumn} <> $${params.length})`);
    }
    // eslint-disable-next-line no-await-in-loop
    const conflict = await db.query(
      `SELECT 1 FROM anvatrix.asset_field_values WHERE ${where.join(' AND ')} LIMIT 1`,
      params,
    );
    if (conflict.rows.length) {
      addFieldError(result.fieldErrors, item.fieldId, 'unique_value_conflict',
        'This value is already in use.');
    }
  }
  if (Object.keys(result.fieldErrors).length) {
    fail(422, 'validation_failed', { fields: result.fieldErrors });
  }
  return typed;
}

async function claimRuntimeAttachments(
  db, tenantId, ownerType, ownerId, values, actorUserId,
) {
  const fileItems = values.filter((item) => FILE_FIELD_TYPES.has(item.fieldType));
  for (const item of fileItems) {
    // eslint-disable-next-line no-await-in-loop
    const { rows } = await db.query(
      `UPDATE anvatrix.asset_attachments
          SET field_definition_id = COALESCE(field_definition_id, $3),
              owner_type = $4, owner_id = $5, claimed_at = now(), updated_at = now()
        WHERE tenant_id = $1 AND id = ANY($2::uuid[])
          AND status = 'confirmed'
          AND (
            (owner_id IS NULL AND claimed_at IS NULL AND uploaded_by = $6)
            OR (owner_type = $4 AND owner_id = $5 AND claimed_at IS NOT NULL)
          )
          AND (field_definition_id IS NULL OR field_definition_id = $3)
        RETURNING id`,
      [tenantId, item.value, item.fieldDefinitionId, ownerType, ownerId, actorUserId || null],
    );
    if (rows.length !== item.value.length) {
      fail(409, 'attachment_claim_conflict', { field_id: item.fieldId });
    }
  }
}

async function persistRuntimeValues(db, {
  tenantId, ownerType, ownerId, values, actorUserId,
}) {
  const column = ownerColumn(ownerType);
  if (!UUID_RE.test(String(ownerId || ''))) fail(400, 'invalid_owner_id');
  if (!Array.isArray(values)) fail(400, 'invalid_runtime_values');
  const clearFieldIds = values.clearFieldIds === undefined ? [] : values.clearFieldIds;
  if (!Array.isArray(clearFieldIds)
      || clearFieldIds.some((fieldId) => !UUID_RE.test(String(fieldId || '')))) {
    fail(400, 'invalid_runtime_values');
  }
  const fieldIds = [...new Set([
    ...clearFieldIds,
    ...values.map((item) => item.stableFieldId),
  ])];
  if (!fieldIds.length) return { count: 0, cleared: 0 };
  if (values.length) {
    await claimRuntimeAttachments(db, tenantId, ownerType, ownerId, values, actorUserId);
  }
  await db.query(
    `DELETE FROM anvatrix.asset_field_values
      WHERE tenant_id = $1 AND ${column} = $2 AND stable_field_id = ANY($3::uuid[])`,
    [tenantId, ownerId, fieldIds],
  );
  try {
    for (const item of values) {
      const ownerValues = {
        asset_record_id: null,
        assignment_id: null,
        request_id: null,
        event_id: null,
      };
      ownerValues[column] = ownerId;
      // eslint-disable-next-line no-await-in-loop
      await db.query(
        `INSERT INTO anvatrix.asset_field_values
           (tenant_id, asset_type_id, schema_version_id, field_definition_id,
            stable_field_id, asset_record_id, assignment_id, request_id, event_id,
            text_value, numeric_value, boolean_value, date_value, timestamp_value,
            option_value_ids, json_value, uniqueness_scope, unique_value_hash)
         VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14,$15,
                 $16::jsonb,$17,$18)`,
        [
          tenantId, item.assetTypeId, item.schemaVersionId, item.fieldDefinitionId,
          item.stableFieldId, ownerValues.asset_record_id, ownerValues.assignment_id,
          ownerValues.request_id, ownerValues.event_id, item.textValue, item.numericValue,
          item.booleanValue, item.dateValue, item.timestampValue, item.optionValueIds,
          item.jsonValue === null ? null : JSON.stringify(item.jsonValue),
          item.uniquenessScope, item.uniqueValueHash,
        ],
      );
    }
  } catch (error) {
    if (error?.code === '23505') fail(409, 'unique_value_conflict');
    throw error;
  }
  return { count: values.length, cleared: clearFieldIds.length };
}

function formatRuntimeValue(row, optionsById = new Map()) {
  switch (row.field_type) {
    case 'short_text':
    case 'long_text': return row.text_value;
    case 'integer': return Number(row.numeric_value);
    case 'decimal': return row.numeric_value;
    case 'currency_inr': return canonicalDecimal(row.numeric_value, 2, true);
    case 'boolean': return row.boolean_value;
    case 'date': return row.date_value;
    case 'datetime': return row.timestamp_value;
    case 'single_select': {
      const id = row.option_value_ids?.[0];
      return id ? {
        id,
        label: optionsById.get(`${row.field_definition_id}:${id}`)?.label || 'Retired option',
      } : null;
    }
    case 'multi_select': return (row.option_value_ids || []).map((id) => ({
      id,
      label: optionsById.get(`${row.field_definition_id}:${id}`)?.label || 'Retired option',
    }));
    case 'image':
    case 'private_document': return row.json_value || [];
    default: return null;
  }
}

async function getRuntimeValues(db, {
  tenantId, ownerType, ownerId, actorRole = 'admin', scope,
}) {
  const column = ownerColumn(ownerType);
  const params = [tenantId, ownerId];
  const where = [`fv.tenant_id = $1`, `fv.${column} = $2`];
  if (scope) {
    params.push(canonicalScope(scope));
    where.push(`fd.scope = $${params.length}`);
  }
  if (!['super_admin', 'admin'].includes(actorRole)) {
    if (actorRole === 'manager') where.push(`fd.visibility <> 'admin_only'`);
    else where.push(`fd.visibility = 'assigned_employee_manager_admin'`);
  }
  const { rows } = await db.query(
    `SELECT fv.stable_field_id, fv.field_definition_id, fd.field_key, fd.scope,
            fd.field_type, fd.label, fd.help_text, fd.visibility, fd.sort_order,
            fv.text_value, fv.numeric_value, fv.boolean_value, fv.date_value,
            fv.timestamp_value, fv.option_value_ids, fv.json_value
       FROM anvatrix.asset_field_values fv
       JOIN anvatrix.asset_field_definitions fd
         ON fd.id = fv.field_definition_id AND fd.tenant_id = fv.tenant_id
      WHERE ${where.join(' AND ')}
      ORDER BY fd.scope, fd.sort_order, fd.field_key`,
    params,
  );
  const definitionIds = [...new Set(rows
    .filter((row) => row.option_value_ids?.length)
    .map((row) => row.field_definition_id))];
  let optionsById = new Map();
  if (definitionIds.length) {
    const options = await db.query(
      `SELECT field_definition_id, stable_option_id, label, is_active
         FROM anvatrix.asset_field_options
        WHERE tenant_id = $1 AND field_definition_id = ANY($2::uuid[])`,
      [tenantId, definitionIds],
    );
    optionsById = new Map(options.rows.map((option) => [
      `${option.field_definition_id}:${option.stable_option_id}`,
      option,
    ]));
  }
  return rows.map((row) => ({
    field_id: row.stable_field_id,
    field_key: row.field_key,
    scope: row.scope,
    field_type: row.field_type,
    label: row.label,
    help_text: row.help_text,
    value: formatRuntimeValue(row, optionsById),
  }));
}

module.exports = {
  FIELD_TYPES,
  FIELD_SCOPES,
  TRACKING_MODES,
  RETURN_POLICIES,
  ACKNOWLEDGEMENT_POLICIES,
  VISIBILITIES,
  CONDITION_OPERATORS,
  UNIQUE_SCOPES,
  AssetSchemaError,
  canonicalScope,
  schemaForRole,
  listStarterTemplates,
  cloneTemplate,
  prepareDraftFields,
  validateFieldValues,
  normalizeFieldValue: normalizeValue,
  validateRuntimeValues,
  persistRuntimeValues,
  getRuntimeValues,
  formatRuntimeValue,
  listAssetTypes,
  fetchAssetType,
  loadSchemaByVersion,
  getSchemaByVersion,
  getSchema,
  createAssetType,
  saveDraft,
  publishSchema,
  duplicateAssetType,
  setAssetTypeStatus,
  schemaChecksum,
  _test: {
    typeBasicsSchema,
    validationSchema,
    conditionalRuleSchema,
    normalizeValue,
    groupMatches,
    freshCloneFields,
    draftInputFromField,
    uniquenessHash,
    typeConfigFromBasics,
    typeViewForSchema,
    validateRuntimeAttachments,
    claimRuntimeAttachments,
  },
};
