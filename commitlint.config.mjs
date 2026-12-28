// Matches the pr-checks CI action of Diaszano/workflows.
import { execFileSync } from 'node:child_process';

const types = [
  'feat', 'fix', 'docs', 'style', 'refactor', 'perf', 'test', 'build', 'ci', 'chore', 'revert',
];

const branchPattern = new RegExp(
  `^(main|dependabot/.+|(${[...types, 'hotfix'].join('|')})/[a-z0-9]+(-[a-z0-9]+)*)$`,
);

// Empty on a detached HEAD, as during a rebase.
const currentBranch = () => {
  try {
    return execFileSync('git', ['symbolic-ref', '--quiet', '--short', 'HEAD']).toString().trim();
  } catch {
    return '';
  }
};

const branchName = () => {
  const branch = currentBranch();
  return [
    branch === '' || branchPattern.test(branch),
    `invalid branch name "${branch}". Expected <type>/<kebab-case>, e.g. feat/add-login.`,
  ];
};

export default {
  plugins: [{ rules: { 'branch-name': branchName } }],
  parserPreset: {
    parserOpts: {
      headerPattern: /^([a-z]+)(?:\(([a-z0-9._-]+)\))?!?: ([^ ].*)$/,
      headerCorrespondence: ['type', 'scope', 'subject'],
    },
  },
  // Git writes these itself; CI skips merges, and autosquash removes the others.
  defaultIgnores: false,
  ignores: [(message) => /^(Merge |fixup! |squash! )/.test(message)],
  rules: {
    'branch-name': [2, 'always'],
    'type-empty': [2, 'never'],
    'type-enum': [2, 'always', types],
    'subject-empty': [2, 'never'],
    'header-max-length': [2, 'always', 100],
    'body-leading-blank': [2, 'always'],
    'footer-leading-blank': [2, 'always'],
  },
};
