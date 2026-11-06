# SPDX-License-Identifier: BSD-2-Clause

package Hammer::Project;

use strict;
use warnings;

use Carp;
use File::Spec::Functions qw(catdir catfile splitdir);
use File::Copy;
use File::Path qw(make_path);
use Git::Repository;
use Hammer::Project::Status;
use Hammer::HelperFunc qw(first_index);

sub is_commit_hash { shift =~ /^[0-9a-fA-F]{40}$/ }

#################################
# Git::Repository::Plugin::KK
{
package Git::Repository::Plugin::KK;

  use Git::Repository::Plugin;
  our @ISA      = qw( Git::Repository::Plugin );
  sub _keywords { qw( rev_parse config config_set cat_object merge rebase ) }

  sub rev_parse
  {
    # skip the invocant when invoked as a class method
    return undef if !ref $_[0];
    my $r = shift;
    my $res = $r->run('rev-parse', '--revs-only', @_, { quiet => 1, fatal => [-128 ]});
    return undef unless defined $res;
    return undef unless $res ne '';
    return $res;
  }

  sub cat_object
  {
    # skip the invocant when invoked as a class method
    return undef if !ref $_[0];
    return $_[0]->run('cat-file', '-p', $_[1]);
  }

  sub merge
  {
    my $git = shift;
    my $output = shift;
    my $cmd = $git->command('merge', @_);
    push @$output, $cmd->final_output();
    return $cmd->exit();
  }

  sub rebase
  {
    my $git = shift;
    my $output = shift;
    my $cmd = $git->command('rebase', @_);
    push @$output, $cmd->final_output();
    return $cmd->exit();
  }

  sub config
  {
    my ($git, $var, $type) = @_;
    my @g = ('--get');
    @g = ('--get-all') if wantarray;
    push @g, "--$type" if defined $type;
    my @r = $git->run('config', @g, $var);
    return undef if ($? >> 8) == 1;
    return $r[0] unless wantarray;
    return (@r);
  }

  sub config_set
  {
    my ($git, $var, $value, $type) = @_;
    my @cmd = ('config');
    push @cmd, "--$type" if defined $type;
    $git->run(@cmd, $var, $value);
  }
}

Git::Repository::Plugin::KK->install();


sub new
{
  my ($class, $hash, %o) = @_;
  $hash->{project_name} = $hash->{name} unless defined $hash->{project_name};
  $hash->{_stderr} = $o{stderr};
  $hash->{_stdout} = $o{stdout};
  $hash->{_root}   = $o{root};
  bless $hash, $class;
}

## get the absolute base path to the work tree of this project
sub abs_path
{
  my $self = shift;
  my $base = $self->{_root};
  return catdir($base, $self->{path});
}

#
# get the '.ham' directory for the project
#
sub ham_dir
{ return catdir($_[0]->{_root}, '.ham'); }

#
# get the attic base path for this project
#
sub attic_base_path
{ return catdir($_[0]->ham_dir, 'attic'); }

#
# get the project specific attic dir
#
sub attic_path
{ return catdir($_[0]->attic_base_path, $_[0]->{name} . '.git'); }

sub ham_dir_rel
{
  my ($self, $sub, $dir) = @_;
  $sub = $self->{path} unless defined $sub;
  $sub = substr $sub, 1 if substr($sub, 0, 1) eq '/';
  my @d = splitdir($sub);
  $dir = catdir('..', $dir) foreach @d;
  return $dir;
}

## test if the work tree diretory exists
sub exists { return -e $_[0]->abs_path; }

## get the .git directory for this project
sub gitdir { return catdir($_[0]->abs_path, '.git'); }

## check for the existence of the '.git' directory
sub is_git_repo { return -e $_[0]->gitdir; }

## get the Git::Repository object for this project (incl. a work tree)
sub git
{
  my $self = shift;
  my $err = shift;

  return $self->{_repo} if defined $self->{_repo};

  if (not $self->is_git_repo) {
    push @$err, "$self->{path} is not a git repository (.git missing)" if defined $err;
    return undef;
  }

  my $r = $self->{_bare_repo} = $self->{_repo}
        = Git::Repository->new(git_dir => $self->gitdir,
                               work_tree => $self->abs_path,
                               { env => { LC_ALL => 'C' } });
  if (not defined $r and defined $err) {
    push @$err, "$self->{path} is not a valid git repository";
    return undef;
  }

  return $r;
}

## get the Git::Repository object for this project (bare)
sub bare_git
{
  my $self = shift;
  my $err = shift;
  return $self->{_bare_repo} if defined $self->{_bare_repo};

  if (not $self->is_git_repo) {
    push @$err, "$self->{path} is not a git repository (.git missing)" if defined $err;
    return undef;
  }

  my $r = $self->{_bare_repo} = Git::Repository->new(git_dir => $self->gitdir,
                                                     { env => { LC_ALL => 'C' } });
   if (not defined $r and defined $err) {
    push @$err, "$self->{path} is not a valid git repository";
    return undef;
  }

  return $r;
}

#
# move a project git repo to the attic directory
#
# The project will only be moved to attic if it has a clean
# working tree, the function will fail otherwise.
#
# NOTE: the working tree will be deleted
#
sub store_to_attic
{
  my ($self, $force) = @_;
  return undef if not $self->is_git_repo;
  my $s = $self->status;
  if ($s->is_dirty) {
    if ($force) {
      $self->loginfo("contains changes, forced move");
    } else {
      $self->logerr("contains changes, not moving to attic");
      return 0;
    }
  }

  my $attic_base = $self->attic_base_path;
  make_path($attic_base);

  my $base = $self->abs_path;
  my $git = $self->git($self->{_stderr});
  my @files = map { catdir($base, $_); } split("\0", $git->run('ls-files', '-z'));
  my @dirs = map { catdir($base, $_); }
             sort { $b cmp $a }
             split("\0", $git->run('ls-tree', '-d', '--name-only', '-z', '-r', 'HEAD', { fatal => [-128] }));
  push @dirs, $base;
  $self->loginfo("moving to attic: ".$self->attic_path);
  return 0 unless File::Copy::move($self->gitdir, $self->attic_path);
  unlink(@files);
  foreach my $i (@dirs) { rmdir($i); }
  return 1;
}

#
# restore a project from its git repo in the attic directory
#
sub restore_from_attic
{
  my $self = shift;
  die "internal error: trying to overwrite .git in working copy: ".$self->girdir if $self->is_git_repo;
  return 0 if not -d $self->attic_path;
  make_path($self->abs_path);
  return File::Copy::move($self->attic_path, $self->gitdir);
}

#
# migrate project (git repo and working copy) to its new location
#
# the new location is $self->{path} and the old location relative to
# $self->{_root} must be given as argument.
#
sub migrate_from
{
  my ($self, $old_path) = @_;
  my $old = catdir($self->{_root}, $old_path);
  my $new = $self->abs_path;
  my $n = $self->{name};

  croak "error: source and destination path are equal $old\n"
    if $new eq $old;

  die "error: cannot move $n, source directory does not exist: $old"
    unless -d $old;

  die "error: cannot move $n, destination already exists: $new"
    if -e $new;

  my @new_p = splitdir($new);
  die "error: $n: empty target path"
    unless scalar @new_p;

  # make base path for new location
  my $d = catdir(@new_p[0..$#new_p-1]);
  make_path($d);

  # move to new location
  unless (File::Copy::move($old, $new)) {
    # do cleanup, remove all possibly created empty directories
    my @n = splitdir($self->{path});
    while (scalar @n) {
      rmdir catdir($self->{_root}, @n);
      pop @n;
    }
    die "error: could not move $n from $old to $new: $!";
  }

  # remove old empty directories
  my @old_p = splitdir($old_path);
  while (scalar @old_p) {
    rmdir catdir($self->{_root}, @old_p);
    pop @old_p;
  }

  return 1;
}


## initialize the project work tree (.git)
sub init
{
  my $self = shift;
  Git::Repository->run( init => $self->abs_path, { env => { LC_ALL => 'C' } } );
  $self->{_bare_repo} = $self->{_repo} = Git::Repository->new(work_tree => $self->abs_path,
                                                              { env => { LC_ALL => 'C' } });
  $self->{remote_has_updates} = 1;
}

sub logerr
{
  my $self = shift;
  push @{$self->{_stderr}}, map { "$self->{path}: $_" } @_;
}

sub loginfo
{
  my $self = shift;
  push @{$self->{_stdout}}, map { "$self->{path}: $_" } @_;
}

sub handle_output
{
  my ($self, $cmd) = @_;

  my @cerr = $cmd->stderr->getlines;
  my @cout = $cmd->stdout->getlines;
  $cmd->close;
  chomp @cout;
  chomp @cerr;
  # log normal output immediately, to see the progress
  print STDOUT "$self->{name}: $_\n" foreach @cout;
  # disabled: logging to buffer and delayed output
  # $self->loginfo(@cout);
  if ($cmd->exit != 0) {
    $self->logerr(@cerr);
  } else {
    $self->loginfo(@cerr);
  }
}

sub git_head
{
  my ($self) = @_;
  my $git = $self->git($self->{_stderr});
  return undef unless defined $git;
  return $git->rev_parse('HEAD');
}

sub git_path
{
  my ($self, $relpath) = @_;
  my $git = $self->git($self->{_stderr});
  return undef unless defined $git;
  my $path = $git->command('rev-parse','--git-path',$relpath)->final_output();
  $path = catfile($self->{path}, $path) unless $path =~ m/^\//;
  return $path;
}

sub find_sub_projects {
  my ($self, $all_projects) = @_;

  my $self_path = $self->{path};
  $self_path = './' . $self_path unless $self_path =~ m/^\./;
  $self_path = $self_path . '/' unless $self_path =~ m/\/$/;

  my @subprojects;

  foreach (@$all_projects) {
    my $path = $_->{path};
    next unless $path;
    next if $self->{name} eq $_->{name};
    $path = './' . $path unless $path =~ m/^\./;
    $path = $path . '/' unless $path =~ m/\/$/;

    next unless $path =~ s/^$self_path//;

    push @subprojects, { project => $_, rel_path => $path };
  }

  return \@subprojects;
}

sub update_ham_git_excludes {
  my ($self) = shift;
  my @paths = @_;
  my @exclude_lines;

  my $exclude_file = $self->git_path("info/exclude");

  if (open(my $fh, '<', $exclude_file))
    {
      @exclude_lines = <$fh>;
      close($fh);
    }

  my $ham_section_start =
    first_index { $_ =~ /^#HAM_EXCLUDES_BEGIN/ } @exclude_lines;
  my $ham_section_end   =
    first_index { $_ =~ /^#HAM_EXCLUDES_END/   } @exclude_lines;

  my @misc_excludes;
  if ($ham_section_start != -1 &&
      $ham_section_end != -1 &&
      $ham_section_start < $ham_section_end)
    {
      @misc_excludes = (
        @exclude_lines[0..($ham_section_start-1)],
        @exclude_lines[($ham_section_end+1)..$#exclude_lines],
      );
    }
  else
    {
      @misc_excludes = @exclude_lines;
    }

  my @ham_excludes;
  @ham_excludes = (
    "#HAM_EXCLUDES_BEGIN\n",
    (map { "/$_\n" } sort @paths),
    "#HAM_EXCLUDES_END\n"
  ) if @paths;

  my @new_exclude_lines = (
    @misc_excludes,
    @ham_excludes,
  );

  open(my $fh, '>', $exclude_file) or
    die "Unable to open '$exclude_file': $!";

  print $fh $_ foreach @new_exclude_lines;

  close($fh);

  return 0;
}

# Map the manifest revision to what ham checks out for it.
#
# Must be called after the fetch in sync(). A remote branch is checked out
# as local branch of the same name, a tag or commit hash as detached HEAD.
# Tags are tried before branches.
#
# \return list ($type, $local, $commit): $type is the type of revision (commit,
#         tag or branch); $local is the local branch name, or 'HEAD' for a
#         detached checkout; empty list if the revision is not available
sub resolve_revision
{
  my ($self) = @_;
  my $git = $self->git or return;
  my $rev = $self->{revision};

  return ('commit', 'HEAD', $rev) if is_commit_hash($rev);

  my $commit = $git->rev_parse('--verify', '-q', "refs/tags/$rev^{commit}");
  return ('tag', 'HEAD', $commit) if $commit;

  $commit = $git->rev_parse('--verify', '-q', "refs/remotes/$self->{_remote}{name}/$rev^{commit}");
  return ('branch', $rev, $commit) if $commit;

  return;
}

## do a conditional checkout for sync
sub sync_checkout
{
  my ($self, $opts) = @_;
  my $git = $self->git($self->{_stderr});
  return 0 unless defined $git;

  if (not defined $self->{_remote} or not defined $self->{_remote}->{name}) {
    $self->logerr("has no valid remote");
    return 0;
  }

  if (not defined $self->{revision}) {
    my $remote = $self->{remote} || 'origin';
    my @remote_rev = map { s/(.*?):\s*(.*)\s*$/$2/; $_ }
                     grep /HEAD branch:/,
                     $git->run("remote", "show", $remote);
    if (@remote_rev) {
      $self->{revision} = $remote_rev[0];
    } else {
      $self->logerr("Can not find remote default branch, please provide --branch");
      return 0;
    }
  }

  my ($revtype, $target_head, $commit) = $self->resolve_revision;
  if (not defined $revtype) {
    $self->logerr("has no branch, tag or commit named $self->{revision}");
    return 0;
  }

  # Whether our revision is a tag or commit (provide as detached HEAD)
  my $target_detached = $revtype eq 'tag' || $revtype eq 'commit';
  my @checkout = $target_detached ? ('-q', '--detach', $commit) : ($target_head);

  # Currently checked out branch
  my $head = $git->rev_parse('--abbrev-ref', 'HEAD');

  # Project was restored from attic
  if (delete $self->{need_checkout}) {
    # the tracked files were deleted when the project was moved to the
    # attic: restore them, then check out the revision below
    $self->checkout('--force', "$commit^{tree}", '--', '.');

    print STDERR "checkout $self->{name} @ $self->{path} ($self->{revision})\n";
    $self->checkout(@checkout);
    return 1;
  }

  unless (defined $head) {
    print STDERR "checkout $self->{name} @ $self->{path} ($self->{revision})\n";
    $self->checkout(@checkout);
    return 1;
  }

  my $cmd;
  if ($opts->{rebase}) {
    if ($head ne $target_head) { # Not on right branch
      if (not defined $opts->{upstream}) {
        $self->loginfo("not on " . ($target_detached ? "a detached HEAD" : "branch $target_head") . ", skip rebase");
        return 1;
      }
      print STDERR "checkout $self->{name} @ $self->{path} ($self->{revision})\n";
      $self->checkout(@checkout);
    }
    $cmd = defined $opts->{upstream} ? $git->command('reset', '--hard', $commit)
                                     : $git->command('rebase', $commit);
  } elsif ($head ne $target_head) {
    # Different branch checked out
    # or $head is detached and $target_head isn't
    # or $head isn't detached but $target_head is

    # If revision is not a branch, there's no local branch to update. Skip.
    if ($target_detached) {
      print STDERR "$self->{name} @ $self->{path}: Revision is not a branch, nothing to update.\n";
      return 1;
    }

    # a different branch is checked out: only update the local branch
    $cmd = $git->command('fetch', '.', "$commit:refs/heads/$target_head", {quiet => 1, fatal => [-128]});
  } else {
    # If branch is already checked out
    # or both $head and $target_head are detached.

    # If revision is not a branch and we're already at the right commit in
    # detached HEAD state, then nothing to do.
    if ($target_detached && $git->rev_parse('HEAD') eq $commit) {
      print STDERR "$self->{name} @ $self->{path}: already at $self->{revision}\n";
      return 1;
    }

    # Check if the currently checked out branch is dirty, don't touch if it is.
    my $is_dirty = $opts->{'ignore-untracked'} ? $self->status->is_dirty_ignore_untracked
                                               : $self->status->is_dirty;
    if ($is_dirty) {
      $self->logerr("WARNING: your local working copy has changes, skipping update.",
                    "         you may use 'git stash; ham sync; git stash pop'",
                    "         locally to resolve the problem.");
      return 0;
    }

    if ($head eq 'HEAD') {
      # In detached HEAD state.
      # Check if the latest commit is present on remote, and not lost during checkout.
      if ($git->run('rev-list', '-n1', 'HEAD', '--not', '--tags', '--remotes')) {
        $self->logerr("WARNING: your local detached HEAD has commits not known to the remote, skipping checkout.",
                      "         you may use 'git checkout -b branch-name' to create a local branch",
                      "         before trying 'ham sync' again.");
        return 0;
      }

      print STDERR "checkout $self->{name} @ $self->{path} ($self->{revision})\n";
      $self->checkout(@checkout);

      return 1;
    } else {
      # Branch is checked out. Update from local copy of remote ref.
      $cmd = $git->command('merge', '--ff-only', $commit, {quiet => 1, fatal => [-128]});
    }
  }

  $self->handle_output($cmd);
  return 1;
}

sub add_changeid_hook
{
  my ($self, $opts) = @_;
  my $git = $self->bare_git;

  my $remote = $self->{_remote};
  unless (defined $remote->{review} and $remote->{review} ne '') {
    $git->run(config => '--bool', 'gerrit.createChangeId', 'false');
    return;
  }

  my $hooks = $git->git_dir.'/hooks';
  my $hook_path = catfile($hooks, "commit-msg");
  if (not -e $hook_path) {
    make_path($hooks) unless -d $hooks;
    my $base = $self->{_root};
    if (index($hooks, $base) != 0) {
      $self->logerr("$hooks is not within our repo at $base");
      return 0;
    }

    my $rel_hooks = $self->ham_dir_rel(substr($hooks, length($base)),
                                       '.ham/hooks/commit-msg');
    unlink $hook_path if -l $hook_path && (not -e $hook_path);
    symlink($rel_hooks, $hook_path)
      or $self->logerr("fatal: link $hooks/commit-msg: $!");
  }

  $git->run(config => '--bool', 'gerrit.createChangeId', 'true');
  $git->run(config => '--bool',
            'remote.'.$self->{_remote}->{name}.'.ham', 'true');
  $git->run(config => '--replace-all',
            'ham.'.$self->{_remote}->{name}.'.revision', $self->{revision});
}

## prepare the git repo after sync, incl. checkout
sub prepare
{
  my ($self, $opts) = @_;
  my $res = $self->sync_checkout($opts);
  $self->add_changeid_hook();
  return $res;
}

my $trace = 0;

sub _fetch_progress
{
  local $_ = shift;
  my $self = shift;
  s|\n||gm;
  if (/^\s+(.*)->\s+(.*)\s*$/) {
    $self->{remote_has_updates} = 1;
    $self->loginfo($_);
  }
  if ($_ ne '' and $self->{trace_fetch} or $trace) {
    print STDERR "$self->{name}: $_\n";
    $self->logerr($_);
  } elsif (/^fatal:|^ssh:/) {
    $self->{trace_fetch} = 1;
    print STDERR "$self->{name}: $_\n";
    $self->logerr($_);
  }

  if (/^remote: Finding sources:\s*([0-9]+%).*$/) {
    return "$self->{name}: $1";
  } elsif (/^Receiving object:\s*([0-9]+%).*$/) {
    return "$self->{name}: $1";
  } elsif (/^Resolving deltas:\s*([0-9]+%).*$/) {
    return "$self->{name}: $1";
  }
  return undef;
}

sub _collect
{
  local $_ = shift;
  my $self = shift;
  push @{$self->{output}}, $_;
}

my %checked_ssh_db;

sub check_ssh
{
  # Check that ssh is working ok. This is a bit of a workaround currently as
  # the ssh connection is too deep hidden under the already abstracted git
  # access herein.
  # SSH non-working reasons can be: missing ssh-key and ssh asking for
  # typing in the passphrase; new public host key requesting to answer with
  # yes/no, i.e. it requires interaction with the user

  my ($baseurl) = @_;

  return unless $baseurl =~ m|^(?:git\+)?ssh://([^/]+)|;
  my $host = $1;
  return if defined $checked_ssh_db{$host};

  $checked_ssh_db{$host} = 1;

  system("git ls-remote $baseurl HEAD > /dev/null");
  if ($?) {
    print "ham: ssh returned with error with '$baseurl'\n";
    exit 1;
  }
}

sub fetch
{
  my $self = shift;
  check_ssh($self->{_remote}->{fetch});
  return (
    $self->bare_git->command('fetch', '--progress', @_, { quiet => 1 }),
    out => \&_collect, err => \&_fetch_progress, args => $self,
    finish => sub {
      $self->{trace_fetch} = 0;
      return "done fetching $self->{name}".
             ($self->{remote_has_updates} ? ", has updates" : "")
    }
  );
}

## checkout the work tree
sub checkout
{
  my $r = shift;
  my @args = @_;
  my $branch = \(grep { not /^-/ } @args)[0];
  $$branch =~ s,\{UPSTREAM\},$r->{revision},g;

  my $git = $r->git;
  if (not $git) {
    $r->logerr("is no git repo (may be you need 'sync')");
    return 128;
  }

  push @args, '--' unless grep /^--$/, @args;

  my $head = $git->rev_parse('--abbrev-ref', 'HEAD');
  return 0 if defined $head and $head eq $$branch and @args == 1;
  $head = '' unless defined $head;

  my $cmd = $git->command('checkout', @args, {fatal => [-128], quiet => 1});
  my @cerr = $cmd->stderr->getlines;
  my @cout = $cmd->stdout->getlines;
  $cmd->close;

  if (grep /invalid reference: $$branch/, @cerr) {
    $r->loginfo("has no reference $$branch, stay at the previous head ($head)");
    return 128;
  }
  if (grep /(Already on )|(Switched to branch )'$$branch'/, @cerr) {
    return 0;
  }

  if (grep /Switched to a new branch /, @cerr) {
    # this happens for the initial checkout of a remote branch
    return 0;
  }

  if (grep /pathspec '\.' did not match any file\(s\) known to git/, @cerr) {
    # this happens in empty repos
    return 128;
  }

  if (grep /You are in 'detached HEAD' state./, @cerr) {
    # this happens when e.g. a tag is checked out without creating a branch
    # (e.g. during ham sync). This is actually a Note printed by git to
    # stderr.
    chomp(@cerr);
    $r->loginfo(@cerr);

    return $cmd->exit;
  }

  if (grep /HEAD is now at/, @cerr) {
    # Another message that is not a real error, but printed to stderr by git,
    # e.g. when running ham init with a tag.

    chomp(@cerr);
    $r->loginfo(@cerr);

    return $cmd->exit;
  }

  if (@cerr) {
    chomp(@cerr);
    $r->logerr(@cerr);
  }
  return $cmd->exit;
}

## get the URL used as fetch URL for this project
sub get_fetch_url
{
  my $self = shift;
  return $self->{_remote}->{fetch};
}

sub add_to_alternates
{
  my ($self, $reference_basepath) = @_;

  croak("no path argument given") unless defined $reference_basepath;

  my $ref = catdir($reference_basepath, $self->{path}, '.git', 'objects');
  unless (-d $ref) {
    $self->loginfo("referenced directory '$ref' does not exist, ignoring");
    return 0;
  }

  my $info_dir = catdir($self->gitdir, 'objects', 'info');
  make_path($info_dir);
  my $alternates_file = catfile($info_dir, 'alternates');

  my $A;
  if (open($A, $alternates_file)) {
    if (grep { chomp; $_ eq $ref } (<$A>)) {
      close $A;
      return 1;
    }
    close $A;
  }

  unless (open($A, ">>$alternates_file")) {
    $self->logerr("cannot open $alternates_file: $!");
    return 0;
  }

  print $A "$ref\n";
  close $A;
  return 1;
}

sub hamify_repo
{
  my $self = shift;
  croak "error: $self->{path} is not a git repository"
    unless $self->is_git_repo;

  my $git = $self->git;
  my $ham_remote = $git->config('ham.remote');
  my $ham_prj_name = $git->config('ham.project');
  my $remote_name = $self->{_remote}->{name};
  if (defined $ham_remote) {
    if ($ham_remote eq $remote_name) {
      $git->run(remote => 'set-url', $remote_name, $self->get_fetch_url);
      return 1;
    }

    $git->run(remote => 'remove', $ham_remote);
  }

  my $old_url = $git->config("remote.$remote_name.url");
  if (not defined $old_url) {
    $git->run(remote => 'add', $remote_name, $self->get_fetch_url);
  } elsif ($old_url ne $self->get_fetch_url) {
    $self->logerr("remote $remote_name already exists");
    $self->logerr("  current URL: $old_url");
    $self->logerr("  new URL:     ".$self->get_fetch_url);
    return 0;
  }
  $git->config_set('ham.remote', $remote_name);
  return 1;
}

## sync #############################################
sub sync
{
  my ($self, $opts) = @_;
  my $remote_name = $self->{_remote}->{name};
  my $r;
  make_path($self->abs_path) unless $self->exists;
  if ($self->is_git_repo) {
    $r = $self->bare_git;
    #print STDERR "fetch $self->{project_name} from $remote_name\n";
  } elsif ($self->restore_from_attic) {
    $self->{need_checkout} = 1;
  } else {
    #print "run: ($self->{path}) git clone $remote_name\n";
    $r = $self->init;
  }

  $self->hamify_repo;
  $self->add_to_alternates($opts->{reference}) if defined $opts->{reference};

  return $self->fetch(
    $remote_name,
    "+refs/heads/*:refs/remotes/${remote_name}/*",
    $self->{revision} // (),
  );
}


sub status
{
  my $self = shift;
  my $r = $self->git($self->{_stderr});
  return unless $r;
  return Hammer::Project::Status->new($r->run(status => '--porcelain', '-b'));
}

sub print_status
{
  my $self = shift;
  my $s = $self->status;
  if ($s->is_different or $s->is_dirty) {
    print "project: $self->{name} at ".$self->abs_path."\n";
    print join("\n", @$s)."\n";
  }
  return;
}


sub check_rev_list
{
  my ($prj, $r, $src_br, $rev_list, $relax) = @_;

  my @no_chid = ();
  my %duplicate_chid = ();
  my @duplicate_chid = ();
  my @multiple_chid = ();

  foreach my $c (@$rev_list) {
    my @cmt = $r->cat_object($c);
    my @chid = grep /^Change-Id:/, @cmt;
    if (not @chid) {
      push @no_chid, $c;
      next;
    } elsif (scalar(@chid) > 1) {
      push @multiple_chid, $c;
      next;
    }

    my $chid = $chid[0];
    $chid =~ s/^Change-Id:\s*(\S+)/$1/;

    if ($chid eq '') {
      push @no_chid, $c;
      next;
    }

    if ($duplicate_chid{$chid}) {
      push @{$duplicate_chid{$chid}}, $c;
      push @duplicate_chid, $chid;
      next;
    } else {
      $duplicate_chid{$chid} = [ $c ];
    }
  }

  my $list_errors = sub
  {
    my ($msg, $e) = @_;
    return unless @$e;
    my $logger = 'logerr';
    $logger = 'loginfo' if $relax;
    $prj->$logger("branch $src_br: $msg");
    foreach my $c (@$e) {
      my $x = $r->run('log', '-n', '1' ,'--oneline', '--color=always', $c);
      $prj->$logger("  $x");
    }
  };

  $list_errors->("the following commits have no change ID", \@no_chid);
  $list_errors->("the following commits have multiple change IDs", \@multiple_chid);
  foreach my $id (@duplicate_chid) {
    $list_errors->("the following commits have the same change ID (you should squash them)",
                   $duplicate_chid{$id});
  }

  return 0 if @no_chid or @multiple_chid or @duplicate_chid;
  return 1;
}

## check if a commit exists in this project
sub commit_exists {
  my ($self, $commit) = @_;

  # Doesn't output anything, return code 0 means commit exists
  $self->git()->run('cat-file', '-e', $commit);

  return !($? >> 8);
}

sub check_for_upload
{
  my ($prj, $warn, $src_br, $dst_br, $approve_cb, $relax) = @_;
  my $r = $prj->git($prj->{_stderr});
  my $src_rev = $r->rev_parse($src_br);

  if (not $src_rev) {
    push @$warn, "$prj->{path}: project has no branch $src_br, skipping.";
    return 0;
  }

  if (is_commit_hash($src_br) && !$prj->commit_exists($src_br)) {
    push @$warn, "$prj->{path}: commit id $src_br is not present, skipping.";
    return 0;
  }

  my $remote = $prj->{remote};
  $dst_br = $prj->{revision} unless defined $dst_br;
  $dst_br = 'master' unless defined $dst_br;
  my $rem_br = "$remote/$dst_br";
  my $dst_rev = $r->rev_parse($rem_br);

  if (not $dst_rev) {
    push @$warn, "$prj->{path}: project has no branch $remote/$dst_br, skipping.";
    return 0;
  }

  # skip if there is nothing to do
  return 0 if $src_rev eq $dst_rev;

  my $merge_base;

  eval { $merge_base = $r->run('merge-base', $dst_rev, $src_rev) };

  if (!$merge_base) {
    $prj->logerr("$src_br is not derived from $rem_br");
    return 0;
  }

  my @commits = $r->run('rev-list', '--ancestry-path', "^$merge_base", $src_rev);
  if (not @commits) {
    $prj->logerr("$src_br is not derived from $rem_br");
    return 0;
  }

  # check if all commits have change IDs
  return 0 unless ($prj->check_rev_list($r, $src_br, \@commits, $relax) || $relax);

  # check the number of changes for this branch
  my $num_changes = scalar(@commits);
  if ($num_changes > 1) {
    if (not defined $approve_cb or not $approve_cb->($prj, \@commits)) {
      $prj->logerr("branch $src_br has more than one ($num_changes) change for $rem_br");
      return 0;
    }
  }
  return wantarray ? (1, $src_br, $dst_br) : 1;
}

1;
