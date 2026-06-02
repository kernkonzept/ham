# Hammer (ham)

Hammer is a tool to manage big projects that consist of
multiple git repositories, which are loosely coupled.

It provides global sync of all managed repositories,
global operations for all or a subset of the repositories,
and integration with Gerrit Code Review.

The outstanding feature is support for consistent changes
in multiple repositories.


## Dependencies

On Debian-based systems, install:

    $ apt-get install libgit-repository-perl libxml-parser-perl liburi-perl libpar-packer-perl make

On Fedora or RHEL you need to install:

    $ dnf install perl-Git-Repository-Plugin-AUTOLOAD perl-URI perl-CPAN perl-Test perl-File-pushd perl-XML-Parser perl-PAR-Packer make

On openSUSE or SLE you need to install:

    $ zypper in git make perl perl-base perl-File-pushd perl-Git perl-Pod-Coverage-TrustPod perl-Test-Base perl-Test-Pod perl-Test-Pod-Coverage perl-URI perl-YAML perl-XML-Parser perl-PAR-Packer
    $ cpan install Git::Repository

On Arch Linux, these packages need to be installed from the AUR by a method of your choice:

    $ pacman -S perl-xml-parser perl-uri perl-par-packer make
    $ yay -S perl-git-repository

## Installation

### Variant 1: Simple

Add this folder to your PATH environment variable.

### Variant 2: Packed

1. Run `make`
2. Copy the generated `ham.pl` as `ham` into a folder of your liking
   e.g. /usr/local/bin

## After a perl update

If you're using the Packed variant as described above, it is recommended to redo
the installation process.

## SSH Authentication

ham updates many repositories at once in the background,
typically using ssh as a secure transport. It is
therefore required to use ssh-agent to allow for
non-interactive ssh-authentication.

## Troubleshooting

### "loadable library and perl binaries are mismatched"

This is a generic perl error that happens after a perl update. It means that a
perl module wasn't compiled with the same perl binary as the one currently
executing. This should be fixed by an update of said perl module.

Assuming you're using your distribution's perl installation.

- Perl modules you've installed using cpan/cpanm need to be reinstalled for the
  new perl installation
- Perl modules you've installed through your distribution's package manager need
  to be updated as well.

## Bug reporting

If you encounter a bug with ham, report it "upstream", e.g. via github.com. Be
sure to add the following information when reporting a bug:

- command line used when encountering the bug
- what happened
- what you expect to happen
- output of said bug
- If you've installed the "packed" variant of ham, also include a copy of the
  installed ham binary.
