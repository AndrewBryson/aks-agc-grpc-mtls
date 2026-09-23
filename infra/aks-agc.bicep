param environmentName string
param location string
param nodeResourceGroupName string
param nodeVmSize string = 'Standard_D2ds_v5'
param deployerObjectId string

var uniqueSuffix = uniqueString(subscription().id, resourceGroup().id, environmentName, 'aks-agc')
var aksClusterName = 'aks-${environmentName}-${uniqueSuffix}'
var containerRegistryName = take('acr${environmentName}${uniqueSuffix}', 50)
var virtualNetworkName = 'vnet-${environmentName}-aks-${uniqueSuffix}'
var aksSubnetName = 'snet-aks'
var albSubnetName = 'snet-agc'
var aksIdentityName = 'id-${environmentName}-aks-${uniqueSuffix}'
var kubeletIdentityName = 'id-${environmentName}-kubelet-${uniqueSuffix}'
var albControllerIdentityName = 'id-${environmentName}-alb-${uniqueSuffix}'
var trafficControllerName = 'agc-${environmentName}-${uniqueSuffix}'
var frontendName = 'frontend-grpc'
var associationName = 'association-aks'

var networkContributorRoleDefinitionId = subscriptionResourceId(
  'Microsoft.Authorization/roleDefinitions',
  '4d97b98b-1d4f-4787-a291-c67834d212e7'
)
var managedIdentityOperatorRoleDefinitionId = subscriptionResourceId(
  'Microsoft.Authorization/roleDefinitions',
  'f1a07417-d97a-45cb-824c-7a7467783830'
)
var acrPullRoleDefinitionId = subscriptionResourceId(
  'Microsoft.Authorization/roleDefinitions',
  '7f951dda-4ed3-4680-a7ca-43fe172d538d'
)
var albConfigurationManagerRoleDefinitionId = subscriptionResourceId(
  'Microsoft.Authorization/roleDefinitions',
  'fbc52c3f-28ad-4303-a892-8a056630b8f1'
)
var aksClusterUserRoleDefinitionId = subscriptionResourceId(
  'Microsoft.Authorization/roleDefinitions',
  '4abbcc35-e782-43d8-92c5-2d3f1bd2253f'
)
var aksRbacClusterAdminRoleDefinitionId = subscriptionResourceId(
  'Microsoft.Authorization/roleDefinitions',
  'b1ff04bb-8a4e-4dc4-8eb5-8693973ce19b'
)

resource virtualNetwork 'Microsoft.Network/virtualNetworks@2024-05-01' = {
  name: virtualNetworkName
  location: location
  tags: {
    application: 'grpc-datetime'
    environment: environmentName
  }
  properties: {
    addressSpace: {
      addressPrefixes: [
        '10.40.0.0/16'
      ]
    }
  }
}

resource aksSubnet 'Microsoft.Network/virtualNetworks/subnets@2024-05-01' = {
  name: aksSubnetName
  parent: virtualNetwork
  properties: {
    addressPrefix: '10.40.0.0/22'
    privateEndpointNetworkPolicies: 'Disabled'
    privateLinkServiceNetworkPolicies: 'Enabled'
  }
}

resource albSubnet 'Microsoft.Network/virtualNetworks/subnets@2024-05-01' = {
  name: albSubnetName
  parent: virtualNetwork
  properties: {
    addressPrefix: '10.40.4.0/24'
    delegations: [
      {
        name: 'application-gateway-for-containers'
        properties: {
          serviceName: 'Microsoft.ServiceNetworking/trafficControllers'
        }
      }
    ]
    privateEndpointNetworkPolicies: 'Disabled'
    privateLinkServiceNetworkPolicies: 'Enabled'
  }
}

resource containerRegistry 'Microsoft.ContainerRegistry/registries@2023-07-01' = {
  name: containerRegistryName
  location: location
  sku: {
    name: 'Basic'
  }
  tags: {
    application: 'grpc-datetime'
    environment: environmentName
  }
  properties: {
    adminUserEnabled: false
    dataEndpointEnabled: false
    publicNetworkAccess: 'Enabled'
    zoneRedundancy: 'Disabled'
  }
}

resource aksIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = {
  name: aksIdentityName
  location: location
  tags: {
    application: 'grpc-datetime'
    component: 'aks-control-plane'
  }
}

resource kubeletIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = {
  name: kubeletIdentityName
  location: location
  tags: {
    application: 'grpc-datetime'
    component: 'aks-kubelet'
  }
}

resource albControllerIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = {
  name: albControllerIdentityName
  location: location
  tags: {
    application: 'grpc-datetime'
    component: 'alb-controller'
  }
}

resource aksSubnetContributor 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(aksSubnet.id, aksIdentity.id, networkContributorRoleDefinitionId)
  scope: aksSubnet
  properties: {
    roleDefinitionId: networkContributorRoleDefinitionId
    principalId: aksIdentity.properties.principalId
    principalType: 'ServicePrincipal'
  }
}

resource kubeletIdentityOperator 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(kubeletIdentity.id, aksIdentity.id, managedIdentityOperatorRoleDefinitionId)
  scope: kubeletIdentity
  properties: {
    roleDefinitionId: managedIdentityOperatorRoleDefinitionId
    principalId: aksIdentity.properties.principalId
    principalType: 'ServicePrincipal'
  }
}

resource acrPull 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(containerRegistry.id, kubeletIdentity.id, acrPullRoleDefinitionId)
  scope: containerRegistry
  properties: {
    roleDefinitionId: acrPullRoleDefinitionId
    principalId: kubeletIdentity.properties.principalId
    principalType: 'ServicePrincipal'
  }
}

resource albConfigurationManager 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(resourceGroup().id, albControllerIdentity.id, albConfigurationManagerRoleDefinitionId)
  properties: {
    roleDefinitionId: albConfigurationManagerRoleDefinitionId
    principalId: albControllerIdentity.properties.principalId
    principalType: 'ServicePrincipal'
  }
}

resource albSubnetContributor 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(albSubnet.id, albControllerIdentity.id, networkContributorRoleDefinitionId)
  scope: albSubnet
  properties: {
    roleDefinitionId: networkContributorRoleDefinitionId
    principalId: albControllerIdentity.properties.principalId
    principalType: 'ServicePrincipal'
  }
}

resource aksCluster 'Microsoft.ContainerService/managedClusters@2025-09-01' = {
  name: aksClusterName
  location: location
  sku: {
    name: 'Base'
    tier: 'Free'
  }
  identity: {
    type: 'UserAssigned'
    userAssignedIdentities: {
      '${aksIdentity.id}': {}
    }
  }
  tags: {
    application: 'grpc-datetime'
    environment: environmentName
  }
  properties: {
    dnsPrefix: aksClusterName
    nodeResourceGroup: nodeResourceGroupName
    enableRBAC: true
    disableLocalAccounts: true
    aadProfile: {
      managed: true
      enableAzureRBAC: true
      tenantID: tenant().tenantId
    }
    agentPoolProfiles: [
      {
        name: 'system'
        count: 1
        vmSize: nodeVmSize
        osType: 'Linux'
        osSKU: 'AzureLinux'
        mode: 'System'
        type: 'VirtualMachineScaleSets'
        vnetSubnetID: aksSubnet.id
        maxPods: 30
        enableAutoScaling: false
        enableNodePublicIP: false
        osDiskSizeGB: 64
        osDiskType: 'Ephemeral'
      }
    ]
    identityProfile: {
      kubeletidentity: {
        clientId: kubeletIdentity.properties.clientId
        objectId: kubeletIdentity.properties.principalId
        resourceId: kubeletIdentity.id
      }
    }
    networkProfile: {
      networkPlugin: 'azure'
      networkPluginMode: 'overlay'
      networkDataplane: 'cilium'
      networkPolicy: 'cilium'
      loadBalancerSku: 'standard'
      outboundType: 'loadBalancer'
      podCidr: '10.244.0.0/16'
      serviceCidr: '10.42.0.0/16'
      dnsServiceIP: '10.42.0.10'
      ipFamilies: [
        'IPv4'
      ]
    }
    oidcIssuerProfile: {
      enabled: true
    }
    autoUpgradeProfile: {
      upgradeChannel: 'patch'
      nodeOSUpgradeChannel: 'NodeImage'
    }
    storageProfile: {
      diskCSIDriver: {
        enabled: true
      }
      fileCSIDriver: {
        enabled: true
      }
      snapshotController: {
        enabled: true
      }
    }
    securityProfile: {
      workloadIdentity: {
        enabled: true
      }
    }
  }
  dependsOn: [
    aksSubnetContributor
    kubeletIdentityOperator
    acrPull
  ]
}

resource deployerClusterUser 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(aksCluster.id, deployerObjectId, aksClusterUserRoleDefinitionId)
  scope: aksCluster
  properties: {
    roleDefinitionId: aksClusterUserRoleDefinitionId
    principalId: deployerObjectId
    principalType: 'User'
  }
}

resource deployerClusterAdmin 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(aksCluster.id, deployerObjectId, aksRbacClusterAdminRoleDefinitionId)
  scope: aksCluster
  properties: {
    roleDefinitionId: aksRbacClusterAdminRoleDefinitionId
    principalId: deployerObjectId
    principalType: 'User'
  }
}

resource albControllerFederatedCredential 'Microsoft.ManagedIdentity/userAssignedIdentities/federatedIdentityCredentials@2023-01-31' = {
  name: 'alb-controller'
  parent: albControllerIdentity
  properties: {
    audiences: [
      'api://AzureADTokenExchange'
    ]
    issuer: aksCluster.properties.oidcIssuerProfile.issuerURL
    subject: 'system:serviceaccount:azure-alb-system:alb-controller-sa'
  }
}

resource trafficController 'Microsoft.ServiceNetworking/trafficControllers@2023-11-01' = {
  name: trafficControllerName
  location: location
  tags: {
    application: 'grpc-datetime'
    environment: environmentName
  }
}

resource association 'Microsoft.ServiceNetworking/trafficControllers/associations@2023-11-01' = {
  name: associationName
  location: location
  parent: trafficController
  properties: {
    associationType: 'subnets'
    subnet: {
      id: albSubnet.id
    }
  }
  dependsOn: [
    albSubnetContributor
  ]
}

resource frontend 'Microsoft.ServiceNetworking/trafficControllers/frontends@2023-11-01' = {
  name: frontendName
  location: location
  parent: trafficController
  properties: {}
}

output aksClusterName string = aksCluster.name
output containerRegistryName string = containerRegistry.name
output containerRegistryLoginServer string = containerRegistry.properties.loginServer
output albControllerIdentityName string = albControllerIdentity.name
output albControllerPrincipalId string = albControllerIdentity.properties.principalId
output albControllerClientId string = albControllerIdentity.properties.clientId
output applicationGatewayForContainersName string = trafficController.name
output applicationGatewayForContainersId string = trafficController.id
output frontendName string = frontend.name
output frontendFqdn string = frontend.properties.fqdn
