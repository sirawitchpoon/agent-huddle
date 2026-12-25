import HuddleCore
import Testing

@Suite struct RemoteHostTests {
  @Test func theHostsOfAnSSHConfigAreTheOnesNamedOneByOne() {
    let config = """
      Include ~/.other/config
      User git
      Host studio studio-lan   # upstairs
        HostName 192.0.2.7
        User me
      Host github.com
        User git
      host = "attic"
      Host web* !web1 ?x [::1] -v
      #Host cellar
      Host *
        ForwardAgent no
      Match host attic
        User git
      HOST studio garage
      """
    #expect(sshHostNames(in: config) == ["studio", "studio-lan", "attic", "garage"])
    #expect(sshHostNames(in: "User git\nHostName x").isEmpty)
  }
}
