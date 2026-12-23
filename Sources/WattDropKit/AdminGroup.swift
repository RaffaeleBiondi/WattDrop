import Darwin.membership

/// Whether a user is an administrator of this Mac. The app asks before it asks
/// for a password, and the helper before it obeys.
public enum AdminGroup {
    private static let group: gid_t = 80

    public static func contains(_ user: uid_t) -> Bool {
        // Unlike getgrouplist, this follows groups inside groups.
        var person = [UInt8](repeating: 0, count: 16)
        var admins = [UInt8](repeating: 0, count: 16)
        var isMember: Int32 = 0
        guard mbr_uid_to_uuid(user, &person) == 0,
              mbr_gid_to_uuid(group, &admins) == 0,
              mbr_check_membership(&person, &admins, &isMember) == 0
        else { return false }
        return isMember == 1
    }
}
